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
    // 标签加常量偏移：`label + N`。和 TOK_GLOBL 同理，必须放在
    // TOK_DATA..TOK_ALIGN 这个连续区间**之外** —— pass1 的跳读循环用
    // `>= TOK_DATA && <= TOK_ALIGN` 判断"遇到数据伪指令就收尾"，插进去会让
    // 每条带偏移的指令都提前结束跳读
    TOK_PLUS,    // +
    // 数据段伪指令
    // ⚠ 这一整段必须保持**连续**（TOK_DATA..TOK_ALIGN 闭区间）：parser.c 的
    //   pass1 跳读循环用 `>= TOK_DATA && <= TOK_ALIGN` 判断"遇到数据伪指令就
    //   收尾"。新的数据伪指令加在区间**之内**；TOK_GLOBL/TOK_LOCAL 这种
    //   非数据伪指令才放到区间外。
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
    TOK_STRING,  // "..." 字符串字面量
    // 可见性伪指令。必须放在 TOK_DATA..TOK_ALIGN 这个连续区间**之外** ——
    // parser.c 的 pass1 用 `>= TOK_DATA && <= TOK_ALIGN` 判断数据伪指令
    TOK_GLOBL,
    TOK_LOCAL,
} TokenType;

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
