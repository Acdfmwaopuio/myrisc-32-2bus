#ifndef LEXER_H
#define LEXER_H

#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include "instruct_def.h"

// Token 类型
typedef enum {
    TOK_EOF,
    TOK_ERROR,
    TOK_ORG,
    TOK_LABEL,
    TOK_INSN,
    TOK_IDENT,
    TOK_IMM,
    TOK_COLON,
    TOK_COMMA,
    TOK_AT,
    TOK_LPAREN,  // (   —— RISC-V 风格 load/store: lw rd, imm(rs1)
    TOK_RPAREN,  // )
    // 标签加常量偏移：`label + N`。**是操作数**，必须放在 TOK_DATA..TOK_LOCAL
    // 这个伪指令区间**之外** —— pass1 的跳读循环用 IS_DIRECTIVE() 判断
    // "一条指令到此为止"，插进去会让每条带偏移的指令都提前结束跳读
    TOK_PLUS,    // +
    // "..." 字符串字面量。**它是操作数，不是伪指令** —— 必须留在下面那个
    // 伪指令区间之外，理由见 IS_DIRECTIVE() 的注释。
    TOK_STRING,
    //=========================================================================
    // 伪指令 token 的连续区间：闭区间 TOK_DATA .. TOK_DIRECTIVE_LAST
    //=========================================================================
    //   ⚠ 两条硬规矩：
    //     1. 新增伪指令**只能加在区间之内**，并把 TOK_DIRECTIVE_LAST 往后挪；
    //     2. 区间里**绝不能混进操作数类 token**（TOK_STRING / TOK_PLUS / ...）。
    //
    //   为什么：parser.c 的 pass1 读完一条指令后要把它的操作数 token 一路跳
    //   过去，跳读的收尾条件就是 IS_DIRECTIVE()。区间一旦漏掉某个伪指令，
    //   它就会被当成**上一条指令的操作数静默吃掉**。
    //
    //   实测踩到的就是这个：原来的收尾条件写的是 `>= TOK_DATA && <= TOK_ALIGN`，
    //   而 TOK_ALIGN 后面还跟着 TOK_BALIGN / TOK_END / TOK_GLOBL / TOK_LOCAL。
    //   于是
    //       nop
    //       .globl foo        <- 被 nop 当作操作数吃掉
    //       foo:
    //   里 foo 静默变成 LOCAL。症状是**跨 .o 链接报"未定义符号"**，
    //   而错的地方离真正的原因十万八千里（这次是手写汇编里的
    //   `.globl sched_entry` 被前一条 `jal` 吞了）。
    TOK_DATA,
    TOK_RODATA,
    TOK_TEXT,
    TOK_BYTE,
    TOK_SHORT,
    TOK_WORD,
    TOK_QUAD,
    TOK_ASCIZ,
    TOK_ASCII,
    TOK_ALIGN,
    TOK_BALIGN,  // = .align：对齐到 N **字节**（qbe 的 emitlnk 发这个）
    TOK_END,     // `.end` 标记，不产生字节
    TOK_GLOBL,   // .globl / .global：符号设为 global
    TOK_LOCAL,   // .local：符号设为 local（后写覆盖先写，所以能撤销 .globl）
} TokenType;

// 伪指令区间。新增伪指令时只改 TOK_DIRECTIVE_LAST（见上面那段注释）。
#define TOK_DIRECTIVE_FIRST TOK_DATA
#define TOK_DIRECTIVE_LAST  TOK_LOCAL
#define IS_DIRECTIVE(t) \
    ((t) >= TOK_DIRECTIVE_FIRST && (t) <= TOK_DIRECTIVE_LAST)

// Token 结构
#define MAX_LEXEME_LEN 65  // 64 字符 + 1 前缀 (如 ".")

typedef struct {
    TokenType type;
    char lexeme[MAX_LEXEME_LEN];
    union {
        int64_t imm_val;
        Opcode opcode;  // 存储 opcode 枚举值
        char *string_val;  // 字符串字面量（strdup 分配，需 free）
    } value;
    size_t line;
    size_t column;
} Token;

// Lexer 状态
typedef struct {
    const char *src;
    size_t pos;
    size_t length;
    size_t line;
    size_t column;
} Lexer;

// API
void lexer_init(Lexer *lex, const char *src);
Token lexer_next_token(Lexer *lex);

// 工具函数
const char *token_type_str(TokenType type);
const char *opcode_to_mnemonic_str(Opcode op);
void print_token(FILE *out, const Token *tok);

// 文件级词法分析（返回 0 成功）
int lexer_file(const char *input_path, const char *output_path);

#endif
