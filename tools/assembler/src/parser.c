#include "parser.h"
#include "lexer.h"
#include "preprocessor.h"
#include "abi_regs.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

// ========== 符号表 ==========
#define MAX_LABEL_LEN 64

typedef struct {
    char name[MAX_LABEL_LEN];
    uint32_t address;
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

static bool symtab_add(SymbolTable *st, const char *name, uint32_t addr) {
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
    st->entries[st->count].address = addr;
    st->count++;
    return true;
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
    uint32_t pc;
    uint32_t org_addr;
    
    // 字节流输出。动态增长：旧代码是固定 MAX_CODE_BYTES(65536) 且
    // emit_byte 不查边界，超过 64KB 就静默越界写堆。
    uint8_t *code_bytes;
    uint32_t *byte_addrs;
    size_t byte_count;
    size_t byte_cap;
    bool oom;               // 分配失败置位，由 pass 结束后统一检查
    
    // 段跟踪（预留）
    enum { SEC_TEXT, SEC_DATA, SEC_RODATA } current_section;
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

// ========== 字节发射辅助函数 ==========
// 按需倍增。分配失败时不逐个调用点判 bool —— 那样 14 处 emit_byte 会把编码
// 逻辑淹没在错误处理里 —— 而是置 oom 停写，pass 结束后统一检查一次。理由：
// OOM 一旦发生，整个 pass 的结果已经作废，中途多写几个字节毫无意义。
static void emit_byte(Parser *p, uint8_t val) {
    if (p->byte_count == p->byte_cap) {
        size_t ncap = p->byte_cap ? p->byte_cap * 2 : 4096;
        // 注意：realloc 成功后旧指针即失效，所以必须立刻回写，不能等第二次
        // realloc 也成功了再一起赋值
        uint8_t *nb = realloc(p->code_bytes, ncap);
        if (!nb) { p->oom = true; return; }
        p->code_bytes = nb;
        uint32_t *na = realloc(p->byte_addrs, ncap * sizeof(uint32_t));
        if (!na) { p->oom = true; return; }
        p->byte_addrs = na;
        p->byte_cap = ncap;
    }
    p->code_bytes[p->byte_count] = val;
    p->byte_addrs[p->byte_count] = p->pc;
    p->byte_count++;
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
            imm = (int16_t)(label_addr - p->pc);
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
            *imm = (int16_t)(label_addr - p->pc);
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
            imm = (int16_t)(label_addr - p->pc);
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
    p->pc = p->org_addr;
    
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
                p->org_addr = (uint32_t)tok->value.imm_val;
                p->pc = p->org_addr;
                advance(p);
                break;
            
            case TOK_IDENT: {
                Token *next = peek_token(p, 1);
                if (next && next->type == TOK_COLON) {
                    // 标签定义
                    symtab_add(p->symtab, tok->lexeme, p->pc);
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
                    symtab_add(p->symtab, lbl, p->pc);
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
            case TOK_DATA:
            case TOK_RODATA:
            case TOK_TEXT:
                advance(p);
                break;
            
            case TOK_LABEL: {
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IDENT) {
                    fprintf(stderr, "错误：.label 后需要名称 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                symtab_add(p->symtab, tok->lexeme, p->pc);
                advance(p);
                break;
            }
            
            default:
                advance(p);
                break;
        }
    }
    
    return true;
}

// ========== 第二趟扫描：生成代码 ==========
static bool pass2_generate_code(Parser *p) {
    p->pos = 0;
    p->pc = p->org_addr;
    p->byte_count = 0;
    p->current_section = SEC_TEXT;
    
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
                p->org_addr = (uint32_t)tok->value.imm_val;
                p->pc = p->org_addr;
                advance(p);
                break;
            
            case TOK_LABEL:
                advance(p);
                tok = current_token(p);
                if (!tok || tok->type != TOK_IDENT) {
                    fprintf(stderr, "错误：.label 后需要名称 (行 %zu)\n", tok ? tok->line : 0);
                    return false;
                }
                symtab_add(p->symtab, tok->lexeme, p->pc);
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
            
            case TOK_DATA:
            case TOK_RODATA:
            case TOK_TEXT:
                // 段标记（记录段类型，预留）
                if (tok->type == TOK_DATA) p->current_section = SEC_DATA;
                else if (tok->type == TOK_RODATA) p->current_section = SEC_RODATA;
                else p->current_section = SEC_TEXT;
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
    parser.org_addr = 0;
    parser.pc = 0;
    
    SymbolTable symtab;
    symtab_init(&symtab);
    parser.symtab = &symtab;
    
    // 字节流缓冲区交给 emit_byte 按需分配，这里只清零状态
    parser.code_bytes = NULL;
    parser.byte_addrs = NULL;
    parser.byte_count = 0;
    parser.byte_cap = 0;
    parser.oom = false;
    parser.current_section = SEC_TEXT;
    
    uint32_t initial_org = parser.org_addr;
    
    if (!pass1_collect_symbols(&parser)) {
        fprintf(stderr, "第一趟扫描失败\n");
        free(parser.code_bytes);
        free(parser.byte_addrs);
        symtab_free(&symtab);
        free(tokens);
        free(src);
        return -1;
    }
    
    parser.org_addr = initial_org;
    
    if (!pass2_generate_code(&parser) || parser.oom) {
        fprintf(stderr, parser.oom ? "错误：生成代码时内存分配失败\n"
                                   : "第二趟扫描失败\n");
        free(parser.code_bytes);
        free(parser.byte_addrs);
        symtab_free(&symtab);
        free(tokens);
        free(src);
        return -1;
    }
    
    int result;
    if (format == FORMAT_HEX) {
        result = output_hex(output_path, parser.code_bytes, parser.byte_addrs,
                            parser.byte_count);
    } else {
        FILE *out = fopen(output_path, "wb");
        if (!out) {
            fprintf(stderr, "错误：无法打开输出文件 '%s'\n", output_path);
            free(parser.code_bytes);
            free(parser.byte_addrs);
            symtab_free(&symtab);
            free(tokens);
            free(src);
            return -1;
        }
        fwrite(parser.code_bytes, 1, parser.byte_count, out);
        fclose(out);
        result = 0;
    }
    
    printf("汇编成功：生成 %zu 字节\n", parser.byte_count);
    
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
    free(parser.code_bytes);
    free(parser.byte_addrs);
    symtab_free(&symtab);
    free(src);
    return result;
}

// ========== 测试主函数 ==========

