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
    TOK_COMMENT,
} TokenType;

// Token 结构
#define MAX_LEXEME_LEN 65  // 64 字符 + 1 前缀 (如 ".")

typedef struct {
    TokenType type;
    char lexeme[MAX_LEXEME_LEN];
    union {
        int64_t imm_val;
        Opcode opcode;  // 存储 opcode 枚举值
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
