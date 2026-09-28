#include "parser.h"
#include "lexer.h"
#include "preprocessor.h"
#include "abi_regs.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

// ========== 段 ==========
// 原来 .text/.rodata/.data 只是个枚举标记：三段共用一条线性 pc，段切换只改
// 一个变量。现在每段有自己的缓冲、游标、大小和基址 —— 这是让 ld 能按段排布
// 的前提。枚举顺序即段的布局顺序，省掉一张额外的映射表。
typedef enum { SEC_TEXT = 0, SEC_RODATA = 1, SEC_DATA = 2, SEC_COUNT = 3 } SecId;

typedef struct {
    uint8_t *bytes;
    uint32_t *addrs;
    size_t count;
    size_t cap;
    uint32_t cursor;   // 段内游标；段切换时保存/恢复
    uint32_t size;     // pass1 量出的段范围（游标到过的最大位置）
    uint32_t base;     // 基址，pass1 之后统一分配
} Section;

// ========== 符号表 ==========
#define MAX_LABEL_LEN 64

// pass1 走完之前不知道段基址，所以符号只能先记 (段, 段内偏移)，
// 等 assign_bases() 定了基址再由 symtab_resolve() 算出绝对地址。
typedef struct {
    char name[MAX_LABEL_LEN];
    uint8_t section;    // SecId
    uint32_t offset;    // 段内偏移
    uint32_t address;   // base[section] + offset
} Symbol;

// 动态数组。原来是 entries[MAX_SYMBOLS] 定长 1024 —— 多文件链接必然超。
typedef struct {
    Symbol *entries;
    size_t count;
    size_t cap;
} SymbolTable;

static void symtab_init(SymbolTable *st) {
    st->entries = NULL;
    st->count = 0;
    st->cap = 0;
}

static void symtab_free(SymbolTable *st) {
    free(st->entries);
    st->entries = NULL;
    st->count = 0;
    st->cap = 0;
}

static bool symtab_add(SymbolTable *st, const char *name, uint8_t section,
                       uint32_t offset) {
    for (size_t i = 0; i < st->count; i++) {
        if (strcmp(st->entries[i].name, name) == 0) {
            fprintf(stderr, "错误：标签 '%s' 重复定义\n", name);
            return false;
        }
    }
    
    if (st->count == st->cap) {
        size_t ncap = st->cap ? st->cap * 2 : 64;
        Symbol *ne = realloc(st->entries, ncap * sizeof(Symbol));
        if (!ne) {
            fprintf(stderr, "错误：内存分配失败（符号表）\n");
            return false;
        }
        st->entries = ne;
        st->cap = ncap;
    }
    
    strncpy(st->entries[st->count].name, name, MAX_LABEL_LEN - 1);
    // strncpy 在源串不短于 n 时不补 '\0'，而这里的目标是未初始化的堆内存，
    // 所以必须自己封口，否则 strcmp 会读过界
    st->entries[st->count].name[MAX_LABEL_LEN - 1] = '\0';
    st->entries[st->count].section = section;
    st->entries[st->count].offset = offset;
    st->entries[st->count].address = 0;   // 等 symtab_resolve()
    st->count++;
    return true;
}

// 段基址分配完以后，把 (段, 段内偏移) 兑现成绝对地址
static void symtab_resolve(SymbolTable *st, const Section *secs) {
    for (size_t i = 0; i < st->count; i++) {
        st->entries[i].address = secs[st->entries[i].section].base
                               + st->entries[i].offset;
    }
}

static bool symtab_find(SymbolTable *st, const char *name, uint32_t *addr) {
    for (size_t i = 0; i < st->count; i++) {
        if (strcmp(st->entries[i].name, name) == 0) {
            *addr = st->entries[i].address;
            return true;
        }
    }
    return false;
}

// ========== Parser 状态 ==========
typedef struct {
    Token *tokens;
    size_t pos;
    size_t count;
    SymbolTable *symtab;
    
    // 当前段的段内游标。它不再是绝对地址：绝对地址 = secs[cur].base + pc
    uint32_t pc;
    SecId current_section;
    Section secs[SEC_COUNT];
    
    bool oom;               // 分配失败置位，由 pass 结束后统一检查
} Parser;

// ========== Token 流操作 ==========
static Token *current_token(Parser *p) {
    if (p->pos >= p->count) return NULL;
    return &p->tokens[p->pos];
}

static Token *peek_token(Parser *p, size_t offset) {
    if (p->pos + offset >= p->count) return NULL;
    return &p->tokens[p->pos + offset];
}

static void advance(Parser *p) {
    p->pos++;
}

// 获取 token 的标签名（接受 TOK_IDENT 和 TOK_INSN）
static const char *token_label(const Token *tok) {
    if (tok->type == TOK_IDENT) return tok->lexeme;
    if (tok->type == TOK_INSN) return opcode_to_mnemonic_str(tok->value.opcode);
    return NULL;
}

static bool expect(Parser *p, TokenType type) {
    Token *tok = current_token(p);
    if (!tok || tok->type != type) return false;
    advance(p);
    return true;
}

// ========== 解析寄存器 ==========
static bool parse_reg(Parser *p, uint8_t *reg) {
    Token *tok = current_token(p);
    if (!tok || tok->type != TOK_IDENT) return false;
    
    if (tok->lexeme[0] == 'r') {
        // 先试 rN 格式
        char *endptr;
        long val = strtol(tok->lexeme + 1, &endptr, 10);
        if (*endptr == '\0' && val >= 0 && val <= 15) {
            *reg = (uint8_t)val;
            advance(p);
            return true;
        }
        // 不是 rN 格式，继续检查 ABI 名
    }
    
    // ABI 寄存器别名 (ra/sp/a0..., 也可能以 r 开头的 rclass 等)
    int r = abi_reg_lookup(tok->lexeme);
    if (r < 0) {
        fprintf(stderr, "错误：无效寄存器 '%s' (行 %zu)\n", tok->lexeme, tok->line);
        return false;
    }
    *reg = (uint8_t)r;
    advance(p);
    return true;
}

// ========== 解析操作数类型 ==========
typedef enum {
    OP_IMM,
    OP_LABEL,
} OpType;

typedef struct {
    OpType type;
    int64_t imm_val;
    char label[MAX_LABEL_LEN];
} Operand;

static bool parse_operand(Parser *p, Operand *op) {
    Token *tok = current_token(p);
    if (!tok) return false;
    
    switch (tok->type) {
        case TOK_AT:
            advance(p);
            tok = current_token(p);
            if (!tok || !token_label(tok)) {
                fprintf(stderr, "错误：@ 后需要标签名 (行 %zu)\n", tok ? tok->line : 0);
                return false;
            }
            op->type = OP_LABEL;
            strncpy(op->label, token_label(tok), MAX_LABEL_LEN - 1);
            advance(p);
            return true;
            
        case TOK_IMM:
            op->type = OP_IMM;
            op->imm_val = tok->value.imm_val;
            advance(p);
            return true;
            
        default:
            return false;
    }
}

// ========== 当前写入位置 ==========
// 绝对地址。pc 现在只是段内游标，所以要加上当前段的基址。
static uint32_t cur_addr(const Parser *p) {
    return p->secs[p->current_section].base + p->pc;
}

// 段切换：先把本段游标存回去，再载入目标段的游标。
// 基址为 0 的单段程序永远不会走到这里，所以对现有程序是零影响。
static void switch_section(Parser *p, SecId id) {
    p->secs[p->current_section].cursor = p->pc;
    p->current_section = id;
    p->pc = p->secs[id].cursor;
}

// 两趟扫描开始时各调一次
static void sections_reset(Parser *p) {
    for (int i = 0; i < SEC_COUNT; i++) {
        p->secs[i].cursor = 0;
        p->secs[i].size = 0;
    }
    p->current_section = SEC_TEXT;
    p->pc = 0;
}

// pass1 每处理完一个 token 调一次：段的"大小"是游标到过的最大位置
static void section_bump_size(Parser *p) {
    Section *s = &p->secs[p->current_section];
    if (p->pc > s->size) s->size = p->pc;
}

// 段基址：按枚举顺序（.text → .rodata → .data）依次排布，各段 4 字节对齐。
// 这就是 O3 里 ld 要做的同一件事，先在汇编器内部做一遍 —— 单段、.text 基址
// 为 0 时与旧行为完全一致。
static void assign_bases(Parser *p) {
    uint32_t addr = 0;
    for (int i = 0; i < SEC_COUNT; i++) {
        addr = (addr + 3u) & ~3u;
        p->secs[i].base = addr;
        addr += p->secs[i].size;
    }
}

// ========== 字节发射辅助函数 ==========
// 写进"当前段"的缓冲，按需倍增。分配失败时不逐个调用点判 bool —— 那样 14 处
// emit_byte 会把编码逻辑淹没在错误处理里 —— 而是置 oom 停写，pass 结束后统一
// 检查一次。理由：OOM 一旦发生，整个 pass 的结果已经作废，中途多写几个字节
// 毫无意义。
static void emit_byte(Parser *p, uint8_t val) {
    Section *s = &p->secs[p->current_section];
    if (s->count == s->cap) {
        size_t ncap = s->cap ? s->cap * 2 : 4096;
        // 注意：realloc 成功后旧指针即失效，所以必须立刻回写，不能等第二次
        // realloc 也成功了再一起赋值
        uint8_t *nb = realloc(s->bytes, ncap);
        if (!nb) { p->oom = true; return; }
        s->bytes = nb;
        uint32_t *na = realloc(s->addrs, ncap * sizeof(uint32_t));
        if (!na) { p->oom = true; return; }
        s->addrs = na;
        s->cap = ncap;
    }
    s->bytes[s->count] = val;
    s->addrs[s->count] = cur_addr(p);
    s->count++;
    p->pc++;
}

// ========== 编码指令 - 使用结构体位域 ==========

// ----- I-type 编码 -----
static uint32_t encode_i_type(uint8_t opcode, uint8_t rd, uint8_t rs1, int16_t imm) {
    instr_i_t instr = {0};
    instr.fields.opcode = opcode;
    instr.fields.rdr = rd;
    instr.fields.rs1 = rs1;
    instr.fields.simm = (uint16_t)imm;
    return instr.u32;
}

// ----- R-type 编码 -----
static uint32_t encode_r_type(uint8_t opcode, uint8_t rd, uint8_t rs1, uint8_t rs2) {
    instr_r_t instr = {0};
    instr.fields.opcode = opcode;
    instr.fields.rdr = rd;
    instr.fields.rs1 = rs1;
    instr.fields.rs2 = rs2;
    return instr.u32;
}

// ----- SW-type 编码 - 使用结构体位域 -----
static uint32_t encode_sw_type(uint8_t opcode, uint8_t rs1, uint8_t rs2, int16_t imm) {
    instr_sw_t instr = {0};
    instr.fields.opcode = opcode;
    instr.fields.simm_hi4b = (uint8_t)((uint16_t)imm >> 12);
    instr.fields.rs1 = rs1;
    instr.fields.rs2 = rs2;
    instr.fields.simm_lo12b = (uint16_t)(imm & 0xFFF);
    return instr.u32;
}

// ========== 语义处理器函数类型 ==========
typedef bool (*SemHandler)(Parser *p, uint8_t opcode, uint32_t *instr, size_t line);

// ========== 语义处理器实现 ==========
// 零操作数指令：nop, iret
static bool handle_sem_zero(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    (void)line; (void)p;
    if (opcode == OPCODE_NOP) {
        /* nop is a pseudo-instruction: addi r0, r0, 0 = 0x00000001
         * Raw opcode 0x00000000 would hang the CPU (opcode 0 has no microcode). */
        *instr = 0x00000001;
    } else {
        instr_r_t i = {0};
        i.fields.opcode = opcode;
        *instr = i.u32;
    }
    return true;
}

// R-type ALU 指令：add, cmp, and, or, shl, rol, orr
static bool handle_sem_alu_r(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs1, rs2;
    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs1)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs2)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    *instr = encode_r_type(opcode, rd, rs1, rs2);
    return true;
}

// I-type ALU 指令：addi, shli, roli, subi (及 jalr/load)
static bool handle_sem_alu_i(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs1;
    int16_t imm;
    Token *tok;
    
    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs1)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    
    tok = current_token(p);
    switch (tok ? tok->type : TOK_EOF) {
        case TOK_AT: {
            advance(p);
            tok = current_token(p);
            if (!tok || !token_label(tok)) {
                fprintf(stderr, "错误：期望标签或立即数 (行 %zu)\n", line);
                return false;
            }
            const char *lbl = token_label(tok);
            uint32_t label_addr;
            if (!symtab_find(p->symtab, lbl, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", lbl, line);
                return false;
            }
            imm = (int16_t)(label_addr - cur_addr(p));
            advance(p);
            break;
        }
        case TOK_IDENT:
        case TOK_ERROR: {
            const char *lbl;
            if (tok->type == TOK_IDENT)
                lbl = token_label(tok);
            else
                lbl = tok->lexeme[0] == '.' ? tok->lexeme : NULL;
            if (!lbl) {
                fprintf(stderr, "错误：期望标签或立即数 (行 %zu)\n", line);
                return false;
            }
            uint32_t label_addr;
            if (!symtab_find(p->symtab, lbl, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", lbl, line);
                return false;
            }
            /* lo12 — lui+addi 地址加载时 addi 只需要低 12 位 */
            uint32_t lo = label_addr & 0xFFF;
            imm = (int16_t)(lo & 0x800 ? (int)(lo | 0xFFFFF000) : (int)lo);
            advance(p);
            break;
        }
        case TOK_IMM: {
            imm = (int16_t)tok->value.imm_val;
            advance(p);
            break;
        }
        default:
            fprintf(stderr, "错误：期望标签或立即数 (行 %zu)\n", line);
            return false;
    }
    
    *instr = encode_i_type(opcode, rd, rs1, imm);
    return true;
}

// ========== 解析内存操作数的偏移量 ==========
// 支持三种写法：
//   imm      立即数
//   @label   相对当前 PC 的偏移
//   label    标签；lo12_labels=true 时取低 12 位（配 lui+addi），否则取绝对地址
static bool parse_offset(Parser *p, int16_t *imm, bool lo12_labels, size_t line) {
    Token *tok = current_token(p);

    switch (tok ? tok->type : TOK_EOF) {
        case TOK_AT: {
            advance(p);
            tok = current_token(p);
            if (!tok || !token_label(tok)) {
                fprintf(stderr, "错误：@ 后需要标签名 (行 %zu)\n", line);
                return false;
            }
            const char *lbl = token_label(tok);
            uint32_t label_addr;
            if (!symtab_find(p->symtab, lbl, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", lbl, line);
                return false;
            }
            *imm = (int16_t)(label_addr - cur_addr(p));
            advance(p);
            return true;
        }
        case TOK_IDENT:
        case TOK_ERROR: {
            const char *lbl;
            if (tok->type == TOK_IDENT)
                lbl = token_label(tok);
            else
                lbl = tok->lexeme[0] == '.' ? tok->lexeme : NULL;
            if (!lbl) {
                fprintf(stderr, "错误：期望偏移量 (行 %zu)\n", line);
                return false;
            }
            uint32_t label_addr;
            if (!symtab_find(p->symtab, lbl, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", lbl, line);
                return false;
            }
            if (lo12_labels) {
                uint32_t lo = label_addr & 0xFFF;
                *imm = (int16_t)(lo & 0x800 ? (int)(lo | 0xFFFFF000) : (int)lo);
            } else {
                *imm = (int16_t)label_addr;
            }
            advance(p);
            return true;
        }
        case TOK_IMM:
            *imm = (int16_t)tok->value.imm_val;
            advance(p);
            return true;
        default:
            fprintf(stderr, "错误：期望偏移量（立即数或标签）(行 %zu)\n", line);
            return false;
    }
}

// 当前位置是否是 "寄存器," 的传统写法（用于区分新旧两种操作数顺序）
static bool looks_like_legacy_reg(Parser *p) {
    Token *t1 = current_token(p);
    Token *t2 = peek_token(p, 1);
    return t1 && t1->type == TOK_IDENT && t2 && t2->type == TOK_COMMA;
}

// 加载指令：lw / lb
//   RISC-V 风格（推荐）: lw rd, imm(rs1)
//   传统风格           : lw rd, rs1, imm
static bool handle_sem_load(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs1;
    int16_t imm;

    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }

    if (looks_like_legacy_reg(p)) {
        /* 传统风格：lw rd, rs1, imm */
        if (!parse_reg(p, &rs1)) {
            fprintf(stderr, "错误：期望基址寄存器 (行 %zu)\n", line);
            return false;
        }
        if (!expect(p, TOK_COMMA)) {
            fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
            return false;
        }
        if (!parse_offset(p, &imm, true, line)) return false;
    } else {
        /* RISC-V 风格：lw rd, imm(rs1) */
        if (!parse_offset(p, &imm, true, line)) return false;
        if (!expect(p, TOK_LPAREN)) {
            fprintf(stderr, "错误：期望 '('（load 应写成 `lw rd, imm(rs1)`）(行 %zu)\n", line);
            return false;
        }
        if (!parse_reg(p, &rs1)) {
            fprintf(stderr, "错误：期望基址寄存器 (行 %zu)\n", line);
            return false;
        }
        if (!expect(p, TOK_RPAREN)) {
            fprintf(stderr, "错误：期望 ')' (行 %zu)\n", line);
            return false;
        }
    }

    *instr = encode_i_type(opcode, rd, rs1, imm);
    return true;
}

// 存储指令：sw / sb
//   RISC-V 风格（推荐）: sw rs2, imm(rs1)    rs2=数据, rs1=基址
//   传统风格           : sw rs1, rs2, imm    rs1=基址, rs2=数据
static bool handle_sem_store(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rs1, rs2, first;
    int16_t imm;

    if (!parse_reg(p, &first)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }

    if (looks_like_legacy_reg(p)) {
        /* 传统风格：sw rs1(基址), rs2(数据), imm */
        rs1 = first;
        if (!parse_reg(p, &rs2)) {
            fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
            return false;
        }
        if (!expect(p, TOK_COMMA)) {
            fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
            return false;
        }
        if (!parse_offset(p, &imm, false, line)) return false;
    } else {
        /* RISC-V 风格：sw rs2(数据), imm(rs1) */
        rs2 = first;
        if (!parse_offset(p, &imm, false, line)) return false;
        if (!expect(p, TOK_LPAREN)) {
            fprintf(stderr, "错误：期望 '('（store 应写成 `sw rs2, imm(rs1)`）(行 %zu)\n", line);
            return false;
        }
        if (!parse_reg(p, &rs1)) {
            fprintf(stderr, "错误：期望基址寄存器 (行 %zu)\n", line);
            return false;
        }
        if (!expect(p, TOK_RPAREN)) {
            fprintf(stderr, "错误：期望 ')' (行 %zu)\n", line);
            return false;
        }
    }

    *instr = encode_sw_type(opcode, rs1, rs2, imm);
    return true;
}

// 条件分支指令：beq, bneq, bgt, blt
static bool handle_sem_branch(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rs1, rs2;
    int16_t imm;
    Operand operand;
    
    if (!parse_reg(p, &rs1)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs2)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    
    if (!parse_operand(p, &operand)) {
        fprintf(stderr, "错误：期望操作数 (行 %zu)\n", line);
        return false;
    }
    
    switch (operand.type) {
        case OP_LABEL: {
            uint32_t label_addr;
            if (!symtab_find(p->symtab, operand.label, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", operand.label, line);
                return false;
            }
            imm = (int16_t)(label_addr - cur_addr(p));
            break;
        }
        case OP_IMM:
            imm = (int16_t)operand.imm_val;
            break;
    }
    
    *instr = encode_sw_type(opcode, rs1, rs2, imm);
    return true;
}

// 跳转指令：jalr
static bool handle_sem_jump(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    return handle_sem_alu_i(p, opcode, instr, line);
}

// 特殊指令：not (rd, rs1)
static bool handle_sem_special(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs1;
    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs1)) {
        fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
        return false;
    }
    *instr = encode_r_type(opcode, rd, rs1, 0);
    return true;
}

// LUI 指令: `lui rd, imm` — 2 操作数
// 编码: opcode[7:0] | rd[11:8] | uimm20[31:12]

/* 从 TOK_ERROR（.label）或 TOK_IDENT（label）提取标签名 */
static const char *resolve_label_token(Token *tok) {
    if (tok->type == TOK_IDENT)
        return token_label(tok);
    if (tok->type == TOK_ERROR && tok->lexeme[0] == '.')
        return tok->lexeme;  /* .labelname 直接用 lexeme */
    return NULL;
}

static bool handle_sem_lui(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd;
    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误: 期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ',' (行 %zu)\n", line);
        return false;
    }
    Token *tok = current_token(p);
    uint32_t imm = 0;
    instr_lui_t i = {0};
    i.fields.opcode = opcode;
    i.fields.rdr = rd;
    if (tok && tok->type == TOK_IMM) {
        imm = (uint32_t)tok->value.imm_val;
        advance(p);
        i.fields.uimm20 = imm & 0xFFFFF;
    } else if (tok) {
        const char *lbl = resolve_label_token(tok);
        if (lbl) {
            /* lui rd, label — 加载标签绝对地址的高 20 位 */
            uint32_t label_addr;
            if (!symtab_find(p->symtab, lbl, &label_addr)) {
                fprintf(stderr, "错误：未定义标签 '%s' (行 %zu)\n", lbl, line);
                return false;
            }
            /* hi20 = (addr + 0x800) >> 12 — 补偿后续 addi 的符号扩展 */
            uint32_t hi20 = (label_addr + 0x800) >> 12;
            i.fields.uimm20 = hi20 & 0xFFFFF;
            advance(p);
        } else {
            fprintf(stderr, "错误: 期望立即数或标签 (行 %zu)\n", line);
            return false;
        }
    } else {
        fprintf(stderr, "错误: 期望立即数或标签 (行 %zu)\n", line);
        return false;
    }
    *instr = i.u32;
    return true;
}

// ========== 分发表：根据语义类型路由到对应处理器 =========
static const SemHandler g_sem_handlers[INSN_SEM_COUNT] = {
    [INSN_SEM_NONE]   = NULL,        // 未定义
    [INSN_SEM_ALU_R]  = handle_sem_alu_r,
    [INSN_SEM_ALU_I]  = handle_sem_alu_i,
    [INSN_SEM_LOAD]   = handle_sem_load,
    [INSN_SEM_STORE]  = handle_sem_store,
    [INSN_SEM_BRANCH] = handle_sem_branch,
    [INSN_SEM_JUMP]   = handle_sem_jump,
    [INSN_SEM_SPECIAL]= handle_sem_special,
    [INSN_SEM_ZERO]   = handle_sem_zero,
    [INSN_SEM_LUI]    = handle_sem_lui,
};

// ========== 解析指令 ==========
static bool parse_instruction(Parser *p, uint32_t *instr) {
    Token *tok = current_token(p);
    if (!tok || tok->type != TOK_INSN) return false;
    
    uint8_t opcode = tok->value.opcode;
    size_t line = tok->line;
    bool is_shri = (strcmp(tok->lexeme, "shri") == 0);
    bool is_shr = (strcmp(tok->lexeme, "shr") == 0);
    advance(p);
    
    // shri 伪指令：方向靠 simm[5] = 1，走 shli 编码
    if (is_shri) opcode = OPCODE_SHLI;
    
    InsnSemantics sem = INSN_SEM(opcode);
    
    // 检查语义类型是否有效
    if (sem >= INSN_SEM_COUNT || g_sem_handlers[sem] == NULL) {
        fprintf(stderr, "错误：未实现的指令语义类型 %d (行 %zu)\n", sem, line);
        return false;
    }
    
    // 调用语义处理器
    int ret = g_sem_handlers[sem](p, opcode, instr, line);
    if (!ret) {
        fprintf(stderr, "调试：opcode=%d(%s), sem=%d\n", opcode, opcode_to_mnemonic(opcode), sem);
        return ret;
    }
    
    // shri: 设置 simm[5]=1, bit 21 = simm[5] 在 32-bit 编码中
    if (is_shri) *instr |= 0x00200000;
    
    // shr: 方向位 bit 21 = 1，用 SHL 编码 + 方向位
    if (is_shr) *instr |= 0x00200000;
    
    return true;
}

// ========== 第一趟扫描：收集符号 ==========
static bool pass1_collect_symbols(Parser *p) {
    p->pos = 0;
    sections_reset(p);
    
    while (true) {
        Token *tok = current_token(p);
        if (!tok || tok->type == TOK_EOF) break;
        
        switch (tok->type) {
            case TOK_ORG:
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IMM) {
                    fprintf(stderr, "错误：.org 后需要立即数 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                // .org 现在只设"本段游标"。对 .text（基址 0）而言与原来的绝对
                // 地址等价；多文件时各 .o 里的 .org 0 才是"从本段开头"，
                // 否则多个文件的 .text 必然在地址 0 处重叠
                p->pc = (uint32_t)tok->value.imm_val;
                advance(p);
                break;
            
            case TOK_IDENT: {
                Token *next = peek_token(p, 1);
                if (next && next->type == TOK_COLON) {
                    // 标签定义
                    symtab_add(p->symtab, tok->lexeme, p->current_section, p->pc);
                    advance(p);
                    advance(p);
                } else if (tok->lexeme[0] == '.') {
                    // 未知的 .directive（如 .balign）— 跳过
                    advance(p);
                } else {
                    // 未知指令
                    fprintf(stderr, "错误：未知指令 '%s' (行 %zu)\n",
                            tok->lexeme, tok->line);
                    return false;
                }
                break;
            }
            
            case TOK_INSN: {
                Token *next = peek_token(p, 1);
                if (next && next->type == TOK_COLON) {
                    // 指令名用作标签 (e.g. "add:")
                    const char *lbl = opcode_to_mnemonic_str(tok->value.opcode);
                    symtab_add(p->symtab, lbl, p->current_section, p->pc);
                    advance(p);
                    advance(p);
                } else {
                    p->pc += 4;
                    advance(p);
                    while (true) {
                        tok = current_token(p);
                        if (!tok || tok->type == TOK_EOF) break;
                        if (tok->type == TOK_INSN || tok->type == TOK_ORG) break;
                        if (tok->type == TOK_IDENT) {
                            Token *n2 = peek_token(p, 1);
                            if (n2 && n2->type == TOK_COLON) break;
                        }
                        // 遇到数据伪指令也停止
                        if (tok->type >= TOK_DATA && tok->type <= TOK_ALIGN) break;
                        advance(p);
                    }
                }
                break;
            }
            
            // 数据伪指令：pass1 中正确跟踪 pc
            case TOK_BYTE: {
                advance(p);
                // 一个或多个 8-bit 立即数，逗号分隔
                do {
                    Token *t = current_token(p);
                    if (!t || t->type != TOK_IMM) break;
                    p->pc++;
                    advance(p);
                } while (current_token(p) && current_token(p)->type == TOK_COMMA ? (advance(p), true) : false);
                break;
            }
            case TOK_WORD: {
                advance(p);
                Token *t = current_token(p);
                if (t && t->type == TOK_IMM) {
                    p->pc += 4;
                    advance(p);
                }
                break;
            }
            case TOK_ASCIZ: {
                advance(p);
                Token *t = current_token(p);
                if (t && t->type == TOK_STRING) {
                    p->pc += (uint32_t)(strlen(t->value.string_val) + 1);  // +1 for NUL
                    advance(p);
                }
                break;
            }
            case TOK_ASCII: {
                advance(p);
                Token *t = current_token(p);
                if (t && t->type == TOK_STRING) {
                    p->pc += (uint32_t)(strlen(t->value.string_val));
                    advance(p);
                }
                break;
            }
            case TOK_ALIGN: {
                advance(p);
                Token *t = current_token(p);
                if (t && t->type == TOK_IMM) {
                    uint32_t align = (uint32_t)t->value.imm_val;
                    if (align < 1) align = 1;
                    uint32_t mask = align - 1;
                    while (p->pc & mask) p->pc++;
                    advance(p);
                }
                break;
            }
            // pass1 必须跟着切段，否则各段的 size 量不准（旧代码这里只 advance）
            case TOK_DATA:
                switch_section(p, SEC_DATA);
                advance(p);
                break;
            case TOK_RODATA:
                switch_section(p, SEC_RODATA);
                advance(p);
                break;
            case TOK_TEXT:
                switch_section(p, SEC_TEXT);
                advance(p);
                break;
            
            case TOK_LABEL: {
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IDENT) {
                    fprintf(stderr, "错误：.label 后需要名称 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                symtab_add(p->symtab, tok->lexeme, p->current_section, p->pc);
                advance(p);
                break;
            }
            
            default:
                advance(p);
                break;
        }
        
        // 段的"大小"= 游标到过的最大位置（.org 会直接跳游标，所以要在这里取）
        section_bump_size(p);
    }
    
    return true;
}

// ========== 第二趟扫描：生成代码 ==========
static bool pass2_generate_code(Parser *p) {
    p->pos = 0;
    sections_reset(p);
    
    while (true) {
        Token *tok = current_token(p);
        if (!tok || tok->type == TOK_EOF) break;
        
        switch (tok->type) {
            case TOK_ORG:
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IMM) {
                    fprintf(stderr, "错误：.org 后需要立即数 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                // .org 现在只设"本段游标"。对 .text（基址 0）而言与原来的绝对
                // 地址等价；多文件时各 .o 里的 .org 0 才是"从本段开头"，
                // 否则多个文件的 .text 必然在地址 0 处重叠
                p->pc = (uint32_t)tok->value.imm_val;
                advance(p);
                break;
            
            case TOK_LABEL:
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IDENT) {
                    fprintf(stderr, "错误：.label 后需要名称 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                // 符号在 pass1 已经收集过了，这里不能再 add —— 原来两趟都调
                // symtab_add，于是任何 .label 都必然撞名报"重复定义"
                advance(p);
                break;
            
            case TOK_INSN: {
                Token *next = peek_token(p, 1);
                if (next && next->type == TOK_COLON) {
                    // 跳过指令名用作标签 (e.g. "add:")
                    advance(p);
                    advance(p);
                } else {
                    uint32_t instr;
                    if (!parse_instruction(p, &instr)) {
                        return false;
                    }
                    emit_byte(p, instr & 0xFF);
                    emit_byte(p, (instr >> 8) & 0xFF);
                    emit_byte(p, (instr >> 16) & 0xFF);
                    emit_byte(p, (instr >> 24) & 0xFF);
                }
                break;
            }
            
            // 数据伪指令
            case TOK_BYTE: {
                advance(p);
                do {
                    Token *t = current_token(p);
                    if (!t || t->type != TOK_IMM) {
                        fprintf(stderr, "错误：期望立即数 (行 %zu)\n", t ? t->line : 0);
                        return false;
                    }
                    emit_byte(p, (uint8_t)(t->value.imm_val & 0xFF));
                    advance(p);
                } while (current_token(p) && current_token(p)->type == TOK_COMMA ? (advance(p), true) : false);
                break;
            }
            
            case TOK_WORD: {
                advance(p);
                Token *t = current_token(p);
                if (!t || t->type != TOK_IMM) {
                    fprintf(stderr, "错误：期望立即数 (行 %zu)\n", t ? t->line : 0);
                    return false;
                }
                uint32_t val = (uint32_t)(t->value.imm_val & 0xFFFFFFFF);
                emit_byte(p, val & 0xFF);
                emit_byte(p, (val >> 8) & 0xFF);
                emit_byte(p, (val >> 16) & 0xFF);
                emit_byte(p, (val >> 24) & 0xFF);
                advance(p);
                break;
            }
            
            case TOK_ASCIZ: {
                advance(p);
                Token *t = current_token(p);
                if (!t || t->type != TOK_STRING) {
                    fprintf(stderr, "错误：期望字符串 (行 %zu)\n", t ? t->line : 0);
                    return false;
                }
                for (char *s = t->value.string_val; *s; s++) {
                    emit_byte(p, (uint8_t)*s);
                }
                emit_byte(p, 0);  // NUL terminator
                advance(p);
                break;
            }
            
            case TOK_ASCII: {
                advance(p);
                Token *t = current_token(p);
                if (!t || t->type != TOK_STRING) {
                    fprintf(stderr, "错误：期望字符串 (行 %zu)\n", t ? t->line : 0);
                    return false;
                }
                for (char *s = t->value.string_val; *s; s++) {
                    emit_byte(p, (uint8_t)*s);
                }
                advance(p);
                break;
            }
            
            case TOK_ALIGN: {
                advance(p);
                Token *t = current_token(p);
                if (!t || t->type != TOK_IMM) {
                    fprintf(stderr, "错误：期望对齐值 (行 %zu)\n", t ? t->line : 0);
                    return false;
                }
                uint32_t align = (uint32_t)t->value.imm_val;
                if (align < 1) align = 1;
                uint32_t mask = align - 1;
                while (p->pc & mask) emit_byte(p, 0);
                advance(p);
                break;
            }
            
            // 切段：存回本段游标、载入目标段游标。旧代码这里只改了一个枚举值，
            // 所以 .text/.rodata/.data 实际共用一条线性 pc
            case TOK_DATA:
                switch_section(p, SEC_DATA);
                advance(p);
                break;
            case TOK_RODATA:
                switch_section(p, SEC_RODATA);
                advance(p);
                break;
            case TOK_TEXT:
                switch_section(p, SEC_TEXT);
                advance(p);
                break;
            
            default:
                advance(p);
                break;
        }
    }
    
    return true;
}

// ========== 输出函数 ==========
static int output_hex(const char *path, uint8_t *bytes, uint32_t *addrs, size_t count) {
    FILE *out = fopen(path, "w");
    if (!out) {
        fprintf(stderr, "错误：无法打开输出文件 '%s'\n", path);
        return -1;
    }
    
    fprintf(out, "// MyRISC-32 Hex Output (byte-level)\n");
    fprintf(out, "// Generated for $readmemh()\n");
    fprintf(out, "\n");
    
    for (size_t i = 0; i < count; i++) {
        if (i == 0 || addrs[i] != addrs[i-1] + 1) {
            fprintf(out, "@%08X\n", (unsigned)addrs[i]);
        }
        fprintf(out, "%02X\n", bytes[i]);
    }
    
    fclose(out);
    return 0;
}

// ========== 镜像拼装 ==========
// 把各段按布局顺序（枚举顺序 = .text → .rodata → .data）拼成扁平镜像。
// 单段程序就是原样拷贝，所以这一步对现有程序无影响；多段时它给出了"段被
// 排到哪里"的唯一答案，O3 的 ld 做的是同一件事。
typedef struct {
    uint8_t *bytes;
    uint32_t *addrs;
    size_t count;
} Image;

static void image_free(Image *img) {
    free(img->bytes);
    free(img->addrs);
    img->bytes = NULL;
    img->addrs = NULL;
    img->count = 0;
}

static bool build_image(Parser *p, Image *img) {
    size_t total = 0;
    for (int i = 0; i < SEC_COUNT; i++) total += p->secs[i].count;
    
    img->bytes = malloc(total ? total : 1);
    img->addrs = malloc((total ? total : 1) * sizeof(uint32_t));
    if (!img->bytes || !img->addrs) {
        fprintf(stderr, "错误：内存分配失败\n");
        image_free(img);
        return false;
    }
    
    size_t n = 0;
    for (int i = 0; i < SEC_COUNT; i++) {
        Section *s = &p->secs[i];
        if (s->count) {
            memcpy(img->bytes + n, s->bytes, s->count);
            memcpy(img->addrs + n, s->addrs, s->count * sizeof(uint32_t));
            n += s->count;
        }
    }
    img->count = n;
    return true;
}

static void sections_free(Parser *p) {
    for (int i = 0; i < SEC_COUNT; i++) {
        free(p->secs[i].bytes);
        free(p->secs[i].addrs);
        p->secs[i].bytes = NULL;
        p->secs[i].addrs = NULL;
        p->secs[i].count = 0;
        p->secs[i].cap = 0;
    }
}

// ========== 主入口 ==========
int parser_file(const char *input_path, const char *output_path, OutputFormat format) {
    FILE *in = fopen(input_path, "r");
    if (!in) {
        fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
        return -1;
    }
    
    fseek(in, 0, SEEK_END);
    long size = ftell(in);
    fseek(in, 0, SEEK_SET);
    
    char *src = malloc(size + 1);
    if (!src) {
        fprintf(stderr, "错误：内存分配失败\n");
        fclose(in);
        return -1;
    }
    
    size_t read_size = fread(src, 1, size, in);
    src[read_size] = '\0';
    fclose(in);

    // 预处理
    PreprocessorResult pp;
    preprocessor_run(input_path, src, &pp);
    free(src);
    if (pp.has_error) {
        fprintf(stderr, "预处理错误: %s\n", pp.error_msg);
        free(pp.output);
        return -1;
    }
    src = pp.output;

    Lexer lex;
    lexer_init(&lex, src);
    
    // token 数组动态增长。上界用"源字符数"当断言而不是随手定一个数：每个
    // token 至少吃掉一个字符，所以 token 数超过字符数只可能是词法器没有
    // 前进（内部错误）—— 据此报错，而不是像原来那样靠 8192 这个魔数兜底
    // （那个上限一超就静默截断 token 流）
    size_t src_len = strlen(src);
    size_t token_cap = 1024;
    Token *tokens = malloc(sizeof(Token) * token_cap);
    if (!tokens) {
        fprintf(stderr, "错误：内存分配失败\n");
        free(src);
        return -1;
    }
    
    size_t token_count = 0;
    Token tok;
    for (;;) {
        if (token_count == token_cap) {
            if (token_count > src_len) {
                fprintf(stderr, "错误：词法分析未前进（token 数已超过源字符数 %zu）\n",
                        src_len);
                free(tokens);
                free(src);
                return -1;
            }
            token_cap *= 2;
            Token *nt = realloc(tokens, sizeof(Token) * token_cap);
            if (!nt) {
                fprintf(stderr, "错误：内存分配失败\n");
                free(tokens);
                free(src);
                return -1;
            }
            tokens = nt;
        }
        tok = lexer_next_token(&lex);
        tokens[token_count++] = tok;
        if (tok.type == TOK_EOF) break;
    }
    
    Parser parser = {0};
    parser.tokens = tokens;
    parser.count = token_count;
    
    SymbolTable symtab;
    symtab_init(&symtab);
    parser.symtab = &symtab;
    
    // 各段缓冲由 emit_byte 按需分配，这里只需清 oom
    parser.oom = false;
    
    if (!pass1_collect_symbols(&parser)) {
        fprintf(stderr, "第一趟扫描失败\n");
        sections_free(&parser);
        symtab_free(&symtab);
        free(tokens);
        free(src);
        return -1;
    }
    
    // 段基址只能在 pass1 量完各段大小之后才分配；基址定了，符号才能从
    // (段, 段内偏移) 兑现成绝对地址
    assign_bases(&parser);
    symtab_resolve(&symtab, parser.secs);
    
    if (!pass2_generate_code(&parser) || parser.oom) {
        fprintf(stderr, parser.oom ? "错误：生成代码时内存分配失败\n"
                                   : "第二趟扫描失败\n");
        sections_free(&parser);
        symtab_free(&symtab);
        free(tokens);
        free(src);
        return -1;
    }
    
    Image img = {0};
    if (!build_image(&parser, &img)) {
        sections_free(&parser);
        symtab_free(&symtab);
        free(tokens);
        free(src);
        return -1;
    }
    
    int result;
    if (format == FORMAT_HEX) {
        result = output_hex(output_path, img.bytes, img.addrs, img.count);
    } else {
        FILE *out = fopen(output_path, "wb");
        if (!out) {
            fprintf(stderr, "错误：无法打开输出文件 '%s'\n", output_path);
            image_free(&img);
            sections_free(&parser);
            symtab_free(&symtab);
            free(tokens);
            free(src);
            return -1;
        }
        fwrite(img.bytes, 1, img.count, out);
        fclose(out);
        result = 0;
    }
    
    printf("汇编成功：生成 %zu 字节\n", img.count);
    
    printf("\n符号表:\n");
    for (size_t i = 0; i < symtab.count; i++) {
        printf("  %s -> 0x%04X\n", symtab.entries[i].name, symtab.entries[i].address);
    }
    
    // 释放字符串 token 的内容
    for (size_t i = 0; i < token_count; i++) {
        if (tokens[i].type == TOK_STRING && tokens[i].value.string_val) {
            free(tokens[i].value.string_val);
        }
    }
    free(tokens);
    image_free(&img);
    sections_free(&parser);
    symtab_free(&symtab);
    free(src);
    return result;
}

// ========== 测试主函数 ==========

