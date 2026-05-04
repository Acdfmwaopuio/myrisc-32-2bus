#include "lexer.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
#include <ctype.h>

// ========== Lexer 辅助函数 ==========
void lexer_init(Lexer *lex, const char *src) {
    lex->src = src;
    lex->pos = 0;
    lex->length = strlen(src);
    lex->line = 1;
    lex->column = 1;
}

static char lexer_peek(Lexer *lex) {
    if (lex->pos >= lex->length) return '\0';
    return lex->src[lex->pos];
}

static char lexer_advance(Lexer *lex) {
    if (lex->pos >= lex->length) return '\0';
    char c = lex->src[lex->pos++];
    if (c == '\n') {
        lex->line++;
        lex->column = 1;
    } else {
        lex->column++;
    }
    return c;
}

static void lexer_skip_whitespace(Lexer *lex) {
    while (true) {
        char c = lexer_peek(lex);
        if (c == '\0') break;
        if (!isspace((unsigned char)c)) break;
        lexer_advance(lex);
    }
}

static Opcode lookup_insn(const char *name) {
    // 伪指令别名：shri → shli, shr → shl
    if (strcmp(name, "shri") == 0) return OPCODE_SHLI;
    if (strcmp(name, "shr")  == 0) return OPCODE_SHL;

    for (int i = 0; i < 256; i++) {
        if (g_insn_records[i].name && strcmp(name, g_insn_records[i].name) == 0) {
            return (Opcode)i;
        }
    }
    return OPCODE_UNKNOWN;  // 未找到
}

static bool parse_imm(const char *str, int64_t *out) {
    char *endptr;
    int64_t val;
    
    if (strncmp(str, "0b", 2) == 0) {
        val = strtoll(str + 2, &endptr, 2);
    } else if (strncmp(str, "0x", 2) == 0) {
        val = strtoll(str + 2, &endptr, 16);
    } else if (strncmp(str, "0o", 2) == 0) {
        val = strtoll(str + 2, &endptr, 8);
    } else {
        val = strtoll(str, &endptr, 10);
    }
    
    if (endptr == str || *endptr != '\0') {
        return false;
    }
    *out = val;
    return true;
}

static size_t read_word(Lexer *lex, char *buf, size_t bufsize) {
    size_t i = 0;
    while (i < bufsize - 1) {
        char c = lexer_peek(lex);
        if (isalnum((unsigned char)c) || c == '_') {
            buf[i++] = c;
            lexer_advance(lex);
        } else {
            break;
        }
    }
    buf[i] = '\0';
    return i;
}

static bool skip_comment(Lexer *lex) {
    char c = lexer_peek(lex);
    
    if (c == '/') {
        lexer_advance(lex);
        char next = lexer_peek(lex);
        
        if (next == '/') {
            lexer_advance(lex);
            while (true) {
                c = lexer_peek(lex);
                if (c == '\0' || c == '\n') break;
                lexer_advance(lex);
            }
            return true;
        } else if (next == '*') {
            lexer_advance(lex);
            while (true) {
                c = lexer_peek(lex);
                if (c == '\0') return false;
                if (c == '*') {
                    lexer_advance(lex);
                    if (lexer_peek(lex) == '/') {
                        lexer_advance(lex);
                        break;
                    }
                } else {
                    lexer_advance(lex);
                }
            }
            return true;
        } else {
            lex->pos--;
            lex->column--;
            return false;
        }
    }
    return false;
}

Token lexer_next_token(Lexer *lex) {
    Token tok = {0};
    tok.line = lex->line;
    tok.column = lex->column;
    
    lexer_skip_whitespace(lex);
    tok.line = lex->line;
    tok.column = lex->column;
    
    char c = lexer_peek(lex);
    if (c == '\0') {
        tok.type = TOK_EOF;
        return tok;
    }
    
    if (skip_comment(lex)) {
        return lexer_next_token(lex);
    }
    
    if (c == ':') {
        lexer_advance(lex);
        tok.type = TOK_COLON;
        strcpy(tok.lexeme, ":");
        return tok;
    }
    
    if (c == ',') {
        lexer_advance(lex);
        tok.type = TOK_COMMA;
        strcpy(tok.lexeme, ",");
        return tok;
    }
    
    if (c == '@') {
        lexer_advance(lex);
        tok.type = TOK_AT;
        strcpy(tok.lexeme, "@");
        return tok;
    }
    
    if (c == '.') {
        lexer_advance(lex);
        char word[MAX_LEXEME_LEN - 1];  // 留 1 字节给 "." 前缀
        read_word(lex, word, sizeof(word));
        
        if (strcmp(word, "org") == 0) {
            tok.type = TOK_ORG;
            strcpy(tok.lexeme, ".org");
            return tok;
        } else if (strcmp(word, "label") == 0) {
            tok.type = TOK_LABEL;
            strcpy(tok.lexeme, ".label");
            return tok;
        } else {
            tok.type = TOK_ERROR;
            snprintf(tok.lexeme, sizeof(tok.lexeme), ".%s", word);
            return tok;
        }
    }
    
    if (isdigit((unsigned char)c) || 
        (c == '-' && isdigit((unsigned char)lexer_peek(lex)))) {
        char word[MAX_LEXEME_LEN];
        read_word(lex, word, sizeof(word));
        
        int64_t val;
        if (parse_imm(word, &val)) {
            tok.type = TOK_IMM;
            tok.value.imm_val = val;
            strncpy(tok.lexeme, word, sizeof(tok.lexeme) - 1);
            return tok;
        } else {
            tok.type = TOK_ERROR;
            strncpy(tok.lexeme, word, sizeof(tok.lexeme) - 1);
            return tok;
        }
    }
    
    if (isalpha((unsigned char)c) || c == '_') {
        char word[MAX_LEXEME_LEN];
        read_word(lex, word, sizeof(word));
        
        Opcode op = lookup_insn(word);
        if (op != OPCODE_UNKNOWN) {
            tok.type = TOK_INSN;
            tok.value.opcode = op;
            strncpy(tok.lexeme, word, sizeof(tok.lexeme) - 1);
            return tok;
        }
        
        tok.type = TOK_IDENT;
        strncpy(tok.lexeme, word, sizeof(tok.lexeme) - 1);
        return tok;
    }
    
    tok.type = TOK_ERROR;
    tok.lexeme[0] = c;
    tok.lexeme[1] = '\0';
    lexer_advance(lex);
    return tok;
}

// ========== 工具函数（公共 API） ==========
const char *token_type_str(TokenType type) {
    switch (type) {
        case TOK_EOF:     return "tok_eof";
        case TOK_ERROR:   return "tok_error";
        case TOK_ORG:     return "tok_org";
        case TOK_LABEL:   return "tok_label";
        case TOK_INSN:    return "tok_insn";
        case TOK_IDENT:   return "tok_ident";
        case TOK_IMM:     return "tok_imm";
        case TOK_COLON:   return "tok_colon";
        case TOK_COMMA:   return "tok_comma";
        case TOK_AT:      return "tok_at";
        case TOK_COMMENT: return "tok_comment";
        default:          return "tok_unknown";
    }
}

const char *opcode_to_mnemonic_str(Opcode op) {
    return opcode_to_mnemonic((uint8_t)op);
}

void print_token(FILE *out, const Token *tok) {
    switch (tok->type) {
        case TOK_EOF:
            fprintf(out, "tok_eof\n");
            break;
        case TOK_ERROR:
            fprintf(out, "tok_error(lexeme=\"%s\", line=%zu)\n", tok->lexeme, tok->line);
            break;
        case TOK_ORG:
        case TOK_LABEL:
        case TOK_AT:
        case TOK_COLON:
        case TOK_COMMA:
            fprintf(out, "%s\n", token_type_str(tok->type));
            break;
        case TOK_INSN:
            fprintf(out, "%s(val=%s)\n", token_type_str(tok->type), opcode_to_mnemonic_str(tok->value.opcode));
            break;
        case TOK_IDENT:
            fprintf(out, "%s(lexeme=\"%s\")\n", token_type_str(tok->type), tok->lexeme);
            break;
        case TOK_IMM:
            fprintf(out, "%s(value=%lld)\n", token_type_str(tok->type), (long long)tok->value.imm_val);
            break;
        default:
            fprintf(out, "tok_unknown(type=%d)\n", tok->type);
    }
}

// ========== 文件级词法分析 ==========
int lexer_file(const char *input_path, const char *output_path) {
    FILE *in = fopen(input_path, "r");
    if (!in) {
        fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
        return -1;
    }
    
    fseek(in, 0, SEEK_END);
    long size = ftell(in);
    fseek(in, 0, SEEK_SET);
    
    char *src = malloc(size + 1);
    if (!src) { fclose(in); return -1; }
    
    size_t read_size = fread(src, 1, size, in);
    src[read_size] = '\0';
    fclose(in);
    
    FILE *out = output_path ? fopen(output_path, "w") : stdout;
    if (!out) { free(src); return -1; }
    
    Lexer lex;
    lexer_init(&lex, src);
    
    Token tok;
    do {
        tok = lexer_next_token(&lex);
        print_token(out, &tok);
    } while (tok.type != TOK_EOF && tok.type != TOK_ERROR);
    
    if (output_path) fclose(out);
    free(src);
    return (tok.type == TOK_EOF) ? 0 : -1;
}

// ========== 测试主函数 ==========
#ifdef test_lexer
#include <getopt.h>

static void print_usage(const char *prog) {
    fprintf(stderr, "用法：%s -i <输入文件> [-o <输出文件>]\n", prog);
}

int main(int argc, char *argv[]) {
    const char *input_path = NULL;
    const char *output_path = NULL;
    
    static struct option long_options[] = {
        {"input", required_argument, 0, 'i'},
        {"output", required_argument, 0, 'o'},
        {"help", no_argument, 0, 'h'},
        {0, 0, 0, 0}
    };
    
    int opt;
    while ((opt = getopt_long(argc, argv, "i:o:h", long_options, NULL)) != -1) {
        switch (opt) {
            case 'i': input_path = optarg; break;
            case 'o': output_path = optarg; break;
            case 'h': default: print_usage(argv[0]); return (opt == 'h') ? 0 : 1;
        }
    }
    
    if (!input_path) {
        fprintf(stderr, "错误：必须指定输入文件\n");
        print_usage(argv[0]);
        return 1;
    }
    
    return lexer_file(input_path, output_path);
}
#endif
