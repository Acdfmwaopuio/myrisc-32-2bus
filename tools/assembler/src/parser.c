#include "parser.h"
#include "lexer.h"
#include "preprocessor.h"
#include "abi_regs.h"
#include "object.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

// 段 / 符号 / 重定位的数据结构在 object.h；符号表操作在 object.c；
// 段排布与重定位回填在 ldcore.c。这里只做"源文件 → ObjFile"。

// .globl / .local 收集到的名字。`.globl foo` 可以出现在 `foo:` 之前，所以先
// 记下来，pass1 走完再统一施加到符号表上。
typedef struct {
    char name[MAX_SYM_LEN];
    bool global;
} SymMark;

// ========== Parser 状态 ==========
typedef struct {
    Token *tokens;
    size_t pos;
    size_t count;
    
    // 编译产物：段 + 符号 + 重定位
    ObjFile obj;
    
    // 当前段的段内游标。它不再是绝对地址：绝对地址 = obj.secs[cur].base + pc
    uint32_t pc;
    SecId current_section;
    
    SymMark *marks;
    size_t nmark, capmark;
    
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
    char label[MAX_SYM_LEN];
    int32_t addend;      // 仅 OP_LABEL 有效，来自 `label + N`
} Operand;

// 标签后面可选的 `+ N` 后缀 —— 目前唯一的重定位 addend 来源（见 object.h）。
//
// 有意只支持"一个非负立即数"这一种形状：`label - 4`、`label + label`、
// `label + 4 + 8` 都不认。C 编译器生成 `&obj[N]` 只需要这一种，多出来的语法
// 既没有测试覆盖也没有真实用户，不如让它报语法错而不是悄悄算错。
// 没写后缀是正常情况（返回 addend=0）。
static bool parse_addend(Parser *p, int32_t *addend, size_t line) {
    *addend = 0;

    Token *tok = current_token(p);
    if (!tok || tok->type != TOK_PLUS) return true;
    advance(p);

    tok = current_token(p);
    if (!tok || tok->type != TOK_IMM) {
        fprintf(stderr, "错误：`+` 后面需要立即数 (行 %zu)\n", line);
        return false;
    }
    if (tok->value.imm_val < 0 || tok->value.imm_val > INT32_MAX) {
        fprintf(stderr, "错误：重定位偏移 %lld 超出 [0, %d] (行 %zu)\n",
                (long long)tok->value.imm_val, INT32_MAX, line);
        return false;
    }
    *addend = (int32_t)tok->value.imm_val;
    advance(p);
    return true;
}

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
            strncpy(op->label, token_label(tok), MAX_SYM_LEN - 1);
            op->label[MAX_SYM_LEN - 1] = '\0';
            advance(p);
            return parse_addend(p, &op->addend, tok->line);
            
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
// 段切换：先把本段游标存回去，再载入目标段的游标。
// 基址为 0 的单段程序永远不会走到这里，所以对现有程序是零影响。
static void switch_section(Parser *p, SecId id) {
    p->obj.secs[p->current_section].cursor = p->pc;
    p->current_section = id;
    p->pc = p->obj.secs[id].cursor;
}

// 两趟扫描开始时的初始化。
// keep_size：pass2 必须**保留** pass1 量出来的 size —— 段基址就是靠它算的
// （assign_bases 在 ldcore_link 里，跑在 pass2 之后）。清零它会让所有段基址
// 变成 0，单段程序看不出来，跨段就全错。
static void sections_reset(Parser *p, bool keep_size) {
    for (int i = 0; i < SEC_COUNT; i++) {
        p->obj.secs[i].cursor = 0;
        p->obj.secs[i].nreloc = 0;
        p->obj.secs[i].align = 4;   // 段对齐，O5 再由 .mo 的字段覆盖
        if (!keep_size) p->obj.secs[i].size = 0;
    }
    p->current_section = SEC_TEXT;
    p->pc = 0;
}

// pass1 每处理完一个 token 调一次：段的"大小"是游标到过的最大位置
static void section_bump_size(Parser *p) {
    Section *s = &p->obj.secs[p->current_section];
    if (p->pc > s->size) s->size = p->pc;
}

// 段内偏移 → 字节下标在 object.c 的 section_index_of()

// ========== 可见性标记 ==========
static bool mark_add(Parser *p, const char *name, bool global) {
    if (p->nmark == p->capmark) {
        size_t ncap = p->capmark ? p->capmark * 2 : 16;
        SymMark *nm = realloc(p->marks, ncap * sizeof(SymMark));
        if (!nm) { p->oom = true; return false; }
        p->marks = nm;
        p->capmark = ncap;
    }
    SymMark *m = &p->marks[p->nmark++];
    strncpy(m->name, name, MAX_SYM_LEN - 1);
    m->name[MAX_SYM_LEN - 1] = '\0';
    m->global = global;
    return true;
}

// pass1 走完、符号齐了，才能把标记施加上去（后写覆盖先写，所以 .local 能撤销
// 前面的 .globl）
static bool marks_apply(Parser *p) {
    for (size_t i = 0; i < p->nmark; i++) {
        bool found = false;
        for (size_t k = 0; k < p->obj.syms.count; k++) {
            Symbol *s = &p->obj.syms.entries[k];
            if (strcmp(s->name, p->marks[i].name) == 0) {
                s->global = p->marks[i].global;
                found = true;
            }
        }
        if (!found) {
            fprintf(stderr, "错误：%s 指定的标签 '%s' 没有定义\n",
                    p->marks[i].global ? ".globl" : ".local", p->marks[i].name);
            return false;
        }
    }
    return true;
}

// ========== 字节发射辅助函数 ==========
// 写进"当前段"的缓冲，按需倍增。分配失败时不逐个调用点判 bool —— 那样 14 处
// emit_byte 会把编码逻辑淹没在错误处理里 —— 而是置 oom 停写，pass 结束后统一
// 检查一次。理由：OOM 一旦发生，整个 pass 的结果已经作废，中途多写几个字节
// 毫无意义。
static void emit_byte(Parser *p, uint8_t val) {
    Section *s = &p->obj.secs[p->current_section];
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
    // 这里记的是**段内偏移**：段基址要等 ldcore_link() 排完布才知道，
    // 由它统一 rebase 成绝对地址
    s->addrs[s->count] = p->pc;
    s->count++;
    p->pc++;
}

// ========== 重定位发射 ==========
// 断点就是当前段的字节下标（s->count），因为语义处理器是在 emit_byte() 之前
// 被调用的。立即数位置留 0 当占位，由 ldcore_link() 回填。
//
// addend 由 `label + N` 语法给出（parse_addend()），链接器按 (S + addend) 算
// 目标地址 —— 这是常量下标访问全局数组（`&obj[N]`）能编译正确的前提。
static bool emit_reloc(Parser *p, RelocType type, const char *sym,
                       int32_t addend, size_t line) {
    Section *s = &p->obj.secs[p->current_section];
    if (s->nreloc == s->capreloc) {
        size_t ncap = s->capreloc ? s->capreloc * 2 : 16;
        Reloc *nr = realloc(s->relocs, ncap * sizeof(Reloc));
        if (!nr) { p->oom = true; return false; }
        s->relocs = nr;
        s->capreloc = ncap;
    }
    Reloc *r = &s->relocs[s->nreloc];
    r->type = type;
    r->bidx = s->count;
    strncpy(r->sym, sym, MAX_SYM_LEN - 1);
    r->sym[MAX_SYM_LEN - 1] = '\0';
    r->addend = addend;
    r->line = (uint32_t)line;
    s->nreloc++;
    return true;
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

// R-type ALU 指令：add, cmp, and, or, shl, sra, orr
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

// 16 位立即数范围校验（有符号）。
//
// 历史：这几个入口以前都是 `(int16_t)tok->value.imm_val` 直接强转，
// 越界值会被**静默截断**，而且截断后还按 16 位符号扩展：
//     li  r7, 65535   -> addi r7, r0, -1      （0xFFFF -> -1，掩码失效）
//     li  r9, 70000   -> addi r9, r0, 4464    （只留低 16 位）
//     lw  r1, r2, 65536 -> 偏移变成 0
// 汇编"成功"、运行结果不对，且不会有任何提示 —— 这类 bug 最难查。
// 现在直接报错；合法写法是 -32768..32767（想表达 0x8000..0xFFFF 的位模式
// 请写负数：本机 ISA 的立即数是符号扩展的，写 -1 而不是 0xFFFF）。
static bool check_imm16(int64_t v, size_t line) {
    if (v < -32768 || v > 32767) {
        fprintf(stderr,
                "错误：立即数 %lld 超出 16 位有符号范围 [-32768, 32767] (行 %zu)\n"
                "      提示：0x8000..0xFFFF 这类位模式请写成负数（如 -1 而不是 0xFFFF）；\n"
                "            更大的常量请用 lui + addi（或 li 的调用方自行拆）\n",
                (long long)v, line);
        return false;
    }
    return true;
}

// I-type ALU 指令：addi, shli, srai, subi (及 jalr/load)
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
            const char *lbl;
            int32_t add;
            advance(p);
            tok = current_token(p);
            if (!tok || !token_label(tok)) {
                fprintf(stderr, "错误：期望标签或立即数 (行 %zu)\n", line);
                return false;
            }
            lbl = token_label(tok);
            advance(p);
            if (!parse_addend(p, &add, line)) return false;
            /* @ = PC 相对。绝大多数指令这里是 16 位 PC 相对偏移（PCREL16）；
               只有 **addi** 例外 —— 它是 `auipc rd, @sym` 的低位那一半，
               重定位要相对**上一条** auipc 的地址算（见 object.h 的
               REL_PCREL_LO12 与 ldcore.c 的硬校验）。 */
            if (opcode == OPCODE_ADDI) {
                if (!emit_reloc(p, REL_PCREL_LO12, lbl, add, line)) return false;
            } else {
                if (!emit_reloc(p, REL_PCREL16, lbl, add, line)) return false;
            }
            imm = 0;              // 占位，由 ldcore_link() 回填
            break;
        }
        case TOK_IDENT:
        case TOK_ERROR: {
            const char *lbl;
            int32_t add;
            if (tok->type == TOK_IDENT)
                lbl = token_label(tok);
            else
                lbl = tok->lexeme[0] == '.' ? tok->lexeme : NULL;
            if (!lbl) {
                fprintf(stderr, "错误：期望标签或立即数 (行 %zu)\n", line);
                return false;
            }
            advance(p);
            if (!parse_addend(p, &add, line)) return false;
            /* lo12 — lui+addi 地址加载时 addi 只需要低 12 位 */
            if (!emit_reloc(p, REL_LO12, lbl, add, line)) return false;
            imm = 0;
            break;
        }
        case TOK_IMM: {
            if (!check_imm16(tok->value.imm_val, line)) return false;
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
            const char *lbl;
            int32_t add;
            advance(p);
            tok = current_token(p);
            if (!tok || !token_label(tok)) {
                fprintf(stderr, "错误：@ 后需要标签名 (行 %zu)\n", line);
                return false;
            }
            lbl = token_label(tok);
            advance(p);
            if (!parse_addend(p, &add, line)) return false;
            if (!emit_reloc(p, REL_PCREL16, lbl, add, line)) return false;
            *imm = 0;
            return true;
        }
        case TOK_IDENT:
        case TOK_ERROR: {
            const char *lbl;
            int32_t add;
            if (tok->type == TOK_IDENT)
                lbl = token_label(tok);
            else
                lbl = tok->lexeme[0] == '.' ? tok->lexeme : NULL;
            if (!lbl) {
                fprintf(stderr, "错误：期望偏移量 (行 %zu)\n", line);
                return false;
            }
            advance(p);
            if (!parse_addend(p, &add, line)) return false;
            // sw 的裸标签走 LO16、lw 的走 LO12 —— 这是既有不一致（见设计文档
            // §4.2），照抄以保字节不变
            if (!emit_reloc(p, lo12_labels ? REL_LO12 : REL_LO16, lbl, add, line))
                return false;
            *imm = 0;
            return true;
        }
        case TOK_IMM:
            if (!check_imm16(tok->value.imm_val, line)) return false;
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
        case OP_LABEL:
            if (!emit_reloc(p, REL_PCREL16, operand.label, operand.addend, line))
                return false;
            imm = 0;
            break;
        case OP_IMM:
            if (!check_imm16(operand.imm_val, line)) return false;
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

// 2 操作数特殊指令路径：rd, rs1（rs2 固定为 0）。
// 原 not 走这里，现在 not 改成了预处理器伪指令，此路径留作它用（如将来的 syscall）。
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
            /* lui rd, label — 取标签绝对地址的高 20 位（hi20 的 +0x800 补偿
             * 由 ldcore_link() 在回填时施加，见设计文档 §4.2）。`label + N`
             * 的 N 也一起交给链接器，否则常量下标会被丢掉 */
            int32_t add;
            advance(p);
            if (!parse_addend(p, &add, line)) return false;
            if (!emit_reloc(p, REL_HI20, lbl, add, line)) return false;
            i.fields.uimm20 = 0;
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

// AUIPC 指令: `auipc rd, imm20` 或 `auipc rd, @label` — 2 操作数
// 编码: opcode[7:0] | rd[11:8] | uimm20[31:12]   ← 和 lui **逐位同形**
// 语义: rd = CUR_PC + (uimm20 << 12)
//
// ⚠ 为什么单开一个语义类型，而不是复用 INSN_SEM_LUI：
//   lui 的标签路径发的是 REL_HI20（**绝对**地址），而 ldcore 回填 REL_HI20 时
//   会施加 +0x800 补偿（配 lui+addi 那对用的，见 ldcore.c 里 REL_HI20 那支）。
//   auipc 是 **PC 相对**，套上那个补偿每个符号都会偏 0x800 —— 而且不报错，
//   只是跑飞。所以这里单开一支，标签走新加的 REL_PCREL_HI20。
//
// 标签形式必须配一条 `addi rd, rd, @同样的符号` 才构成完整地址（低位在那边，
// 见 REL_PCREL_LO12 与 handle_sem_alu_i 的 TOK_AT 分支）：
//     auipc r5, @sym        # 高 20 位
//     addi  r5, r5, @sym    # 低 12 位，**必须紧挨着上一行**
static bool handle_sem_auipc(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd;
    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误: 期望寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ',' (行 %zu)\n", line);
        return false;
    }
    instr_lui_t i = {0};
    i.fields.opcode = opcode;
    i.fields.rdr    = rd;

    Token *tok = current_token(p);
    if (tok && tok->type == TOK_IMM) {
        /* 20 位字段就是加数的 bit[31:12]；负数靠 32 位加回绕表达
           （uimm20=0xFFFFF -> +0xFFFFF000 -> 即 -4096） */
        i.fields.uimm20 = (uint32_t)tok->value.imm_val & 0xFFFFF;
        advance(p);
    } else if (tok && tok->type == TOK_AT) {
        /* PC 相对符号：与分支的 @label 同一个记号（@ = "PC 相对"），
           只是 auipc 只要高 20 位，低位由紧随的 addi 补。 */
        advance(p);
        tok = current_token(p);
        if (!tok || !token_label(tok)) {
            fprintf(stderr, "错误: @ 后需要标签名 (行 %zu)\n", line);
            return false;
        }
        const char *lbl = token_label(tok);
        advance(p);
        int32_t add;
        if (!parse_addend(p, &add, line)) return false;
        if (!emit_reloc(p, REL_PCREL_HI20, lbl, add, line)) return false;
        i.fields.uimm20 = 0;          // 占位，由 ldcore_link() 回填
    } else {
        fprintf(stderr, "错误: 期望立即数或 @标签 (行 %zu)\n", line);
        return false;
    }

    *instr = i.u32;
    return true;
}

// ----- CSR 家族编码：opcode | rd[11:8] | rs1[15:12] | rs2[19:16] | off12[31:20] -----
static uint32_t encode_csr(uint8_t opcode, uint8_t rd, uint8_t rs1,
                           uint8_t rs2, int16_t off) {
    instr_csr_t instr = {0};
    instr.fields.opcode = opcode;
    instr.fields.rdr    = rd;
    instr.fields.rs1    = rs1;
    instr.fields.rs2    = rs2;
    instr.fields.off12  = (uint32_t)off & 0xFFF;   // 有符号 12 位，负数按补码放
    return instr.u32;
}

// CSR 号偏移只收立即数。
//   ⚠ 不走 parse_offset —— 那里遇到标签会发 REL_LO12/REL_PCREL16 重定位，而
//     CSR 号不是代码/数据地址，被链接器回填进去只会得到一个错的号。
static bool parse_csr_off(Parser *p, int16_t *off, size_t line) {
    Token *tok = current_token(p);
    if (!tok || tok->type != TOK_IMM) {
        fprintf(stderr, "错误: 期望立即数（CSR 号偏移不能是标签）(行 %zu)\n", line);
        return false;
    }
    *off = (int16_t)tok->value.imm_val;
    advance(p);
    return true;
}

// csrr rd, rs2, offset —— 读 CSR：rd = csr[R[rs2] + sext12(offset)]
//
// CSR 号不是立即数，而是算出来的（和 addi/lw/sw 同一套 `rs2 + offset` 寻址）。
//   `rs2 = r0` 时 R[0] 恒 0，就退化成"纯立即数号"，所以不需要单独的立即数变体。
// 对应的 rtl 是两个字：先算号存 data_temp[0]，再从 CSR 读口取数 —— 见
//   mcode_srcs/52-csrr 与 rtl-design/cpu_2bus_ver.v 的「CSR 文件」。
static bool handle_sem_csrr(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs2;
    int16_t off;

    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误: 期望目标寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ','（csrr 应写成 `csrr rd, rs2, offset`）(行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs2)) {
        fprintf(stderr, "错误: 期望基址寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_csr_off(p, &off, line)) return false;

    *instr = encode_csr(opcode, rd, /*rs1*/ 0, rs2, off);
    return true;
}

// csrrw rd, rs1, rs2, offset —— 读写 CSR：
//     rd                            = csr[R[rs2] + sext12(offset)]
//     csr[R[rs2] + sext12(offset)]  = R[rs1]
//
// `rd == rs1` 时对 CTX 构成一次**原子交换**：写进 rd 的值落在写口地址
//   {旧 ctx, rd} 上（BSRAM 在时钟沿上采到的是沿前的地址），而 ctx 取的是
//   旧组的 R[rs1]。见 mcode_srcs/53-csrrw。
static bool handle_sem_csrrw(Parser *p, uint8_t opcode, uint32_t *instr, size_t line) {
    uint8_t rd, rs1, rs2;
    int16_t off;

    if (!parse_reg(p, &rd)) {
        fprintf(stderr, "错误: 期望目标寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ','（csrrw 应写成 `csrrw rd, rs1, rs2, offset`）(行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs1)) {
        fprintf(stderr, "错误: 期望写数据寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_reg(p, &rs2)) {
        fprintf(stderr, "错误: 期望基址寄存器 (行 %zu)\n", line);
        return false;
    }
    if (!expect(p, TOK_COMMA)) {
        fprintf(stderr, "错误: 期望 ',' (行 %zu)\n", line);
        return false;
    }
    if (!parse_csr_off(p, &off, line)) return false;

    *instr = encode_csr(opcode, rd, rs1, rs2, off);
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
    [INSN_SEM_AUIPC]  = handle_sem_auipc,
    [INSN_SEM_CSRR]   = handle_sem_csrr,
    [INSN_SEM_CSRRW]  = handle_sem_csrrw,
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

// 数值型数据伪指令的宽度（字节）。不是这四个之一返回 0。
//   .byte=1  .short=2  .word=4  .quad=8
// 两个 pass 共用，免得 pass1 的 pc 跟踪和 pass2 的实际发射对不上 ——
// 那会让后面所有符号的地址整体偏移。
static int data_width(TokenType t) {
    switch (t) {
    case TOK_BYTE:  return 1;
    case TOK_SHORT: return 2;
    case TOK_WORD:  return 4;
    case TOK_QUAD:  return 8;
    default:        return 0;
    }
}

// 数据伪指令里的符号操作数（`.quad sym`）现在**明确不支持**：它是数据段里的
// **绝对**地址，要它工作得先给汇编器加数据段重定位（patch_field 目前硬要求
// 回填点是一条指令），而且它和"位置无关"是矛盾的 —— 真实 RISC-V 靠动态装载器
// 搬 .data.rel.ro 修它，我们没有装载器。
//
// 所以这里**硬报错**而不是静默产 0：`char *tbl[] = {"a"}` 这类写法汇编期就
// 拦住，比运行期读到一个野指针好查得多。
static bool data_sym_error(Token *t, size_t line) {
    fprintf(stderr,
            "错误：行 %zu —— 数据伪指令里不能写符号（如 `.quad sym`）：\n"
            "      那是数据段里的**绝对**地址，本汇编器还没有数据段重定位，\n"
            "      而且它和位置无关代码（PIC）是矛盾的。\n"
            "      文件作用域的初始化指针（`char *tbl[] = {\"a\"}`）就长这样，\n"
            "      改成运行期赋值（`tbl[0] = ...`）或用 `-0x800` 这种常量。\n",
            t ? t->line : line);
    return false;
}

// ========== 第一趟扫描：收集符号 ==========
static bool pass1_collect_symbols(Parser *p) {
    p->pos = 0;
    sections_reset(p, false);   // pass1 负责量各段 size
    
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
                    symtab_add(&p->obj.syms, tok->lexeme, p->current_section, p->pc, false);
                    advance(p);
                    advance(p);
                } else if (tok->lexeme[0] == '.') {
                    /* 未知的 .directive —— **必须硬报错，不能静默跳过**。
                     *
                     * 这里原来是 `advance(p)` 悄悄放过，于是"不认识"的伪指令
                     * 连它的操作数一起被丢掉：`.quad sym` / `.quad 123` 一个
                     * 字节都不发，后面的符号直接顶上来 —— 不是"值是 0"，是
                     * **布局错乱**，而且汇编/链接全程无提示。（qbe 给 long long
                     * 全局量和"文件作用域初始化指针"发的就是 .quad。）
                     *
                     * 要支持一条新伪指令，就在 lexer.c 的 .directive 分支表里
                     * 认下来，再在这里加对应分支；**不要**退回静默跳过。 */
                    fprintf(stderr,
                            "错误：不认识的伪指令 '%s' (行 %zu)\n"
                            "      能认的见 lexer.c 里 '.xxx' 那张分支表；"
                            "不认识的宁可报错也不要静默丢字节\n",
                            tok->lexeme, tok->line);
                    return false;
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
                    symtab_add(&p->obj.syms, lbl, p->current_section, p->pc, false);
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
                        // 遇到**任何伪指令**也停止（不只是数据伪指令）
                        //   ⚠ 这里原来是 `>= TOK_DATA && <= TOK_ALIGN`，
                        //     漏掉了 TOK_ALIGN 之后的 TOK_BALIGN / TOK_END /
                        //     TOK_GLOBL / TOK_LOCAL —— 它们会被当成上一条指令的
                        //     操作数吃掉。最典型的是 `nop` 下一行的 `.globl foo`，
                        //     foo 静默变成 LOCAL，跨 .o 链接才报"未定义符号"。
                        //     区间定义见 lexer.h 的 IS_DIRECTIVE()。
                        if (IS_DIRECTIVE(tok->type)) break;
                        advance(p);
                    }
                }
                break;
            }
            
            // 数值型数据伪指令：pass1 只跟踪 pc
            // ⚠ 这段必须和 pass2 的同名分支**逐字对应**（同样的操作数形式、
            //   同样的宽度）—— 差一点 pass1 量出来的段长就是错的，后面所有
            //   符号地址整体偏移。
            case TOK_BYTE:
            case TOK_SHORT:
            case TOK_WORD:
            case TOK_QUAD: {
                int w = data_width(tok->type);
                size_t dline = tok->line;
                advance(p);
                for (;;) {
                    Token *t = current_token(p);
                    // 符号/标签操作数（`.quad sym`）**必须在这里就报掉**：
                    // 不报的话那个 token 会留在流里，被本 pass 的语句循环
                    // 当成"未知指令" —— 报出来的原因和位置都对不上。
                    // 缺操作数那种情况留给 pass2 报。
                    if (t && t->type != TOK_IMM &&
                        (t->type == TOK_IDENT || t->type == TOK_ERROR ||
                         t->type == TOK_AT))
                        return data_sym_error(t, dline);
                    if (!t || t->type != TOK_IMM) break;
                    p->pc += (uint32_t)w;
                    advance(p);
                    if (current_token(p) && current_token(p)->type == TOK_COMMA) {
                        advance(p);
                        continue;
                    }
                    break;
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
            // .align / .balign —— 都是"对齐到 N 字节"（不是 2^N）。
            // qbe 的 emitlnk() 发的是 .balign，两边必须一致。
            case TOK_ALIGN:
            case TOK_BALIGN: {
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
            // .end —— 只是"到此为止"的标记，不产生字节，也不改 pc
            case TOK_END:
                advance(p);
                break;
            // .globl name / .local name —— 只收集名字，pass1 走完再统一施加
            // （`.globl foo` 可以出现在 `foo:` 之前）
            case TOK_GLOBL:
            case TOK_LOCAL: {
                bool g = (tok->type == TOK_GLOBL);
                advance(p);
                Token *t = current_token(p);
                if (!t || !token_label(t)) {
                    fprintf(stderr, "错误：%s 后需要标签名 (行 %zu)\n",
                            g ? ".globl" : ".local", t ? t->line : 0);
                    return false;
                }
                if (!mark_add(p, token_label(t), g)) return false;
                advance(p);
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
                symtab_add(&p->obj.syms, tok->lexeme, p->current_section, p->pc, false);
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
    sections_reset(p, true);    // 保留 pass1 量出的 size
    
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
            // 数值型数据伪指令：真正发字节
            // ⚠ 必须和 pass1 的同名分支逐字对应（同样的操作数形式与宽度），
            //   否则 pass1 量出的段长和这里实际发的不一致，符号地址整体偏移。
            case TOK_BYTE:
            case TOK_SHORT:
            case TOK_WORD:
            case TOK_QUAD: {
                int w = data_width(tok->type);
                size_t dline = tok->line;
                advance(p);
                for (;;) {
                    Token *t = current_token(p);
                    if (!t) {
                        fprintf(stderr, "错误：%s 后面缺少操作数 (行 %zu)\n",
                                tok->lexeme, dline);
                        return false;
                    }
                    if (t->type != TOK_IMM) return data_sym_error(t, dline);
                    uint64_t v = (uint64_t)t->value.imm_val;   // 小端逐字节
                    for (int i = 0; i < w; i++)
                        emit_byte(p, (uint8_t)((v >> (8 * i)) & 0xFF));
                    advance(p);
                    if (current_token(p) && current_token(p)->type == TOK_COMMA) {
                        advance(p);
                        continue;
                    }
                    break;
                }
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
            
            // .align / .balign —— 对齐到 N 字节，用 0 填
            case TOK_ALIGN:
            case TOK_BALIGN: {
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

            // .end —— 标记，不产生字节
            case TOK_END:
                advance(p);
                break;
            
            // .globl/.local 在 pass2 无事可做，但要连名字一起跳过
            case TOK_GLOBL:
            case TOK_LOCAL:
                advance(p);
                if (current_token(p)) advance(p);
                break;
            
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

// ========== 主入口 ==========
// 编译一个源文件成内存对象；失败返回 NULL（错误已打印）。
// main.c 的多输入模式就是对每个输入调一次，再统一 ldcore_link。
ObjFile *parser_compile(const char *input_path) {
    FILE *in = fopen(input_path, "r");
    if (!in) {
        fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
        return NULL;
    }
    
    fseek(in, 0, SEEK_END);
    long size = ftell(in);
    fseek(in, 0, SEEK_SET);
    
    char *src = malloc(size + 1);
    if (!src) {
        fprintf(stderr, "错误：内存分配失败\n");
        fclose(in);
        return NULL;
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
        return NULL;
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
        return NULL;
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
                return NULL;
            }
            token_cap *= 2;
            Token *nt = realloc(tokens, sizeof(Token) * token_cap);
            if (!nt) {
                fprintf(stderr, "错误：内存分配失败\n");
                free(tokens);
                free(src);
                return NULL;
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
    parser.oom = false;
    symtab_init(&parser.obj.syms);
    snprintf(parser.obj.name, sizeof(parser.obj.name), "%s", input_path);
    
    bool ok = pass1_collect_symbols(&parser);
    if (!ok) fprintf(stderr, "第一趟扫描失败\n");
    
    // 符号齐了才能施加 .globl / .local（标记可以写在定义之前）
    if (ok && !marks_apply(&parser)) ok = false;
    
    // pass2 不再算标签值 —— 它只发占位字节 + 重定位。段基址、符号兑现、回填
    // 全部交给 ldcore_link()，由调用者决定什么时候做
    if (ok && (!pass2_generate_code(&parser) || parser.oom)) {
        fprintf(stderr, parser.oom ? "错误：生成代码时内存分配失败\n"
                                   : "第二趟扫描失败\n");
        ok = false;
    }
    
    // 释放字符串 token 的内容
    for (size_t i = 0; i < token_count; i++) {
        if (tokens[i].type == TOK_STRING && tokens[i].value.string_val) {
            free(tokens[i].value.string_val);
        }
    }
    free(tokens);
    free(src);
    free(parser.marks);
    
    if (!ok) {
        sections_free(&parser.obj);
        symtab_free(&parser.obj.syms);
        return NULL;
    }
    
    // 把栈上的 obj 搬到堆上：指针全部转移，没有深拷贝
    ObjFile *out = malloc(sizeof(ObjFile));
    if (!out) {
        fprintf(stderr, "错误：内存分配失败\n");
        sections_free(&parser.obj);
        symtab_free(&parser.obj.syms);
        return NULL;
    }
    *out = parser.obj;
    return out;
}

// as -i x.s -o x.hex：编译后立刻链接，等价于先 -c 再跑一次 ld
int parser_file(const char *input_path, const char *output_path, OutputFormat format) {
    ObjFile *obj = parser_compile(input_path);
    if (!obj) return -1;
    
    Image img = {0};
    ObjFile *objs[1] = { obj };
    if (!ldcore_link(objs, 1, &img, NULL)) {
        obj_file_free(obj);
        return -1;
    }
    
    bool ok = (format == FORMAT_HEX) ? image_write_hex(&img, output_path)
                                     : image_write_bin(&img, output_path);
    
    printf("汇编成功：生成 %zu 字节\n", img.count);
    printf("\n符号表:\n");
    for (size_t i = 0; i < obj->syms.count; i++) {
        printf("  %s -> 0x%04X\n", obj->syms.entries[i].name,
               obj->syms.entries[i].address);
    }
    
    image_free(&img);
    obj_file_free(obj);
    return ok ? 0 : -1;
}

// ========== 测试主函数 ==========

