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
    bool neg = false;
    const char *p = str;

    // 先剥符号再认进制前缀。
    // 原来直接在 str 上判 "0x"/"0b"/"0o"，于是带负号的十六进制（"-0x800"）
    // 走到十进制分支、在 'x' 处停下判为非法 —— 也就是说**负十六进制字面量
    // 一直是坏的**（"-1"、"-2048" 这类十进制负数是好的，所以一直没被发现）。
    // 新内存图大量依赖 "-0x800" 这种负偏移写法，必须在这里修掉。
    if (*p == '-' || *p == '+') {
        neg = (*p == '-');
        p++;
    }

    if (strncmp(p, "0b", 2) == 0) {
        val = strtoll(p + 2, &endptr, 2);
    } else if (strncmp(p, "0x", 2) == 0) {
        val = strtoll(p + 2, &endptr, 16);
    } else if (strncmp(p, "0o", 2) == 0) {
        val = strtoll(p + 2, &endptr, 8);
    } else {
        val = strtoll(p, &endptr, 10);
    }

    // 十六/二/八进制分支是从 p+2 起扫的，endptr 也要相应地跟 p 比
    if (endptr == p || *endptr != '\0') {
        return false;
    }
    *out = neg ? -val : val;
    return true;
}

// 读取字符串字面量（"..."），支持转义序列，返回 malloc 分配的内存
static char *read_string_literal(Lexer *lex) {
    size_t cap = 128;
    size_t len = 0;
    char *buf = malloc(cap);
    if (!buf) return NULL;
    
    while (true) {
        char c = lexer_peek(lex);
        if (c == '\0') break;  // 未闭合字符串
        if (c == '"') {
            lexer_advance(lex);  // 跳过闭合 "
            buf[len] = '\0';
            return buf;
        }
        if (c == '\\') {
            lexer_advance(lex);  // 跳过反斜杠
            char next = lexer_peek(lex);
            char ch;
            switch (next) {
                case 'n': ch = '\n'; break;
                case 't': ch = '\t'; break;
                case 'r': ch = '\r'; break;
                case '\\': ch = '\\'; break;
                case '"': ch = '"'; break;
                default:  ch = next; break;
            }
            if (len + 1 >= cap) { cap *= 2; buf = realloc(buf, cap); if (!buf) return NULL; }
            buf[len++] = ch;
            lexer_advance(lex);
        } else {
            if (len + 1 >= cap) { cap *= 2; buf = realloc(buf, cap); if (!buf) return NULL; }
            buf[len++] = c;
            lexer_advance(lex);
        }
    }
    
    buf[len] = '\0';
    return buf;
}

static size_t read_word(Lexer *lex, char *buf, size_t bufsize) {
    size_t i = 0;
    while (i < bufsize - 1) {
        char c = lexer_peek(lex);
        if (isalnum((unsigned char)c) || c == '_' || c == '.') {
            buf[i++] = c;
            lexer_advance(lex);
        } else {
            break;
        }
    }
    buf[i] = '\0';
    return i;
}

// 紧挨着的上一个字符是不是标识符的一部分？
//
// 只用来判 `+`/`-`：`addi a0, a0, -4` 里的 `-` 是立即数的符号（前面是空白），
// 而 `msg+4` 里的 `+` 是 `label + N` 的运算符（前面是标识符字符）。词法器没有
// 空白感知能力，只能这样就地回看一个字符 —— 够用，也不需要额外状态。
static bool after_word_char(const Lexer *lex) {
    if (lex->pos == 0) return false;
    unsigned char pc = (unsigned char)lex->src[lex->pos - 1];
    return isalnum(pc) || pc == '_' || pc == '.';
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
    
    if (c == '(') {
        lexer_advance(lex);
        tok.type = TOK_LPAREN;
        strcpy(tok.lexeme, "(");
        return tok;
    }
    
    if (c == ')') {
        lexer_advance(lex);
        tok.type = TOK_RPAREN;
        strcpy(tok.lexeme, ")");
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
        } else if (strcmp(word, "data") == 0) {
            tok.type = TOK_DATA;
            strcpy(tok.lexeme, ".data");
            return tok;
        } else if (strcmp(word, "rodata") == 0) {
            tok.type = TOK_RODATA;
            strcpy(tok.lexeme, ".rodata");
            return tok;
        } else if (strcmp(word, "text") == 0) {
            tok.type = TOK_TEXT;
            strcpy(tok.lexeme, ".text");
            return tok;
        } else if (strcmp(word, "byte") == 0) {
            tok.type = TOK_BYTE;
            strcpy(tok.lexeme, ".byte");
            return tok;
        } else if (strcmp(word, "short") == 0) {
            tok.type = TOK_SHORT;
            strcpy(tok.lexeme, ".short");
            return tok;
        } else if (strcmp(word, "word") == 0) {
            tok.type = TOK_WORD;
            strcpy(tok.lexeme, ".word");
            return tok;
        } else if (strcmp(word, "quad") == 0) {
            /* `.quad`（8 字节）—— qbe 给 long long 全局量和"文件作用域初始化
             * 指针"（`char *tbl[] = {..}`）发的就是它。原来这条不认识，落到
             * 下面那个 IDENT 分支，再被 parser 当"未知 .directive"**静默跳过**
             * —— 连操作数一起丢，后面的符号顶上来，布局直接错乱。 */
            tok.type = TOK_QUAD;
            strcpy(tok.lexeme, ".quad");
            return tok;
        } else if (strcmp(word, "asciz") == 0) {
            tok.type = TOK_ASCIZ;
            strcpy(tok.lexeme, ".asciz");
            return tok;
        } else if (strcmp(word, "ascii") == 0) {
            tok.type = TOK_ASCII;
            strcpy(tok.lexeme, ".ascii");
            return tok;
        } else if (strcmp(word, "align") == 0) {
            tok.type = TOK_ALIGN;
            strcpy(tok.lexeme, ".align");
            return tok;
        } else if (strcmp(word, "balign") == 0) {
            /* GNU 风格的对齐写法，qbe 的 emitlnk() 发的是它（`.balign 8`）。
             * 语义和本汇编器的 `.align N` 一样：对齐到 N **字节**（不是 2^N）。
             * 原来也是静默跳过 —— 而 `.quad` 恰恰需要 8 字节对齐。 */
            tok.type = TOK_BALIGN;
            strcpy(tok.lexeme, ".balign");
            return tok;
        } else if (strcmp(word, "end") == 0) {
            /* `.end` 只是"到此为止"的标记，不产生字节。**显式认下来**是为了
             * 让它别再走"未知 directive"那条路 —— 那条路现在是硬报错。 */
            tok.type = TOK_END;
            strcpy(tok.lexeme, ".end");
            return tok;
        } else if (strcmp(word, "globl") == 0 || strcmp(word, "global") == 0) {
            tok.type = TOK_GLOBL;
            strcpy(tok.lexeme, ".globl");
            return tok;
        } else if (strcmp(word, "local") == 0) {
            tok.type = TOK_LOCAL;
            strcpy(tok.lexeme, ".local");
            return tok;
        } else {
            tok.type = TOK_IDENT;
            snprintf(tok.lexeme, sizeof(tok.lexeme), ".%s", word);
            return tok;
        }
    }
    
    if (isdigit((unsigned char)c) || 
        ((c == '-' || c == '+') && !after_word_char(lex) &&
         lex->pos + 1 < lex->length && isdigit((unsigned char)lex->src[lex->pos + 1]))) {
        char word[MAX_LEXEME_LEN];
        size_t wi = 0;
        // 只保留 '-' 前缀：parse_imm() 自己会处理正负号，而 '+' 写进 word 会让
        // 它被当成进制前缀的一部分。原来 '+' 走进这个分支后一个字符都没吃、
        // word 为空 —— 是**死循环级**的坏（返回空 lexeme 的 TOK_ERROR 且不前进）。
        // 注意只有真的吃了符号才 advance，否则会把数字的首位也跳掉。
        if (c == '-' || c == '+') {
            if (c == '-') word[wi++] = '-';
            lexer_advance(lex);
        }
        wi += read_word(lex, word + wi, MAX_LEXEME_LEN - wi);
        word[wi] = '\0';
        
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

    // `label + N` 里的加号。放在立即数分支**之后**：`+ 4`（前后有空白）走
    // 不进上面那个分支（它的条件是下一个字符必须是数字），于是到这里；
    // `msg+4` 也到这里，因为 after_word_char() 把它从立即数分支里挡掉了
    if (c == '+') {
        lexer_advance(lex);
        tok.type = TOK_PLUS;
        strcpy(tok.lexeme, "+");
        return tok;
    }

    // 字符串字面量："..."
    if (c == '"') {
        lexer_advance(lex);  // 跳过起始 "
        tok.type = TOK_STRING;
        
        tok.value.string_val = read_string_literal(lex);
        if (!tok.value.string_val) {
            tok.type = TOK_ERROR;
            strcpy(tok.lexeme, "string_alloc_fail");
            return tok;
        }
        
        // lexeme 中存预览（前 MAX_LEXEME_LEN-1 字符）
        size_t slen = strlen(tok.value.string_val);
        size_t max_lex = MAX_LEXEME_LEN - 1;
        size_t copy_len = slen < max_lex ? slen : max_lex;
        memcpy(tok.lexeme, tok.value.string_val, copy_len);
        tok.lexeme[copy_len] = '\0';
        return tok;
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
        case TOK_LPAREN:  return "tok_lparen";
        case TOK_RPAREN:  return "tok_rparen";
        case TOK_PLUS:    return "tok_plus";
        case TOK_DATA:    return "tok_data";
        case TOK_RODATA:  return "tok_rodata";
        case TOK_TEXT:    return "tok_text";
        case TOK_BYTE:    return "tok_byte";
        case TOK_SHORT:   return "tok_short";
        case TOK_WORD:    return "tok_word";
        case TOK_QUAD:    return "tok_quad";
        case TOK_ASCIZ:   return "tok_asciz";
        case TOK_ASCII:   return "tok_ascii";
        case TOK_ALIGN:   return "tok_align";
        case TOK_BALIGN:  return "tok_balign";
        case TOK_END:     return "tok_end";
        case TOK_STRING:  return "tok_string";
        case TOK_GLOBL:   return "tok_globl";
        case TOK_LOCAL:   return "tok_local";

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
        case TOK_LPAREN:
        case TOK_RPAREN:
        case TOK_PLUS:
        case TOK_DATA:
        case TOK_RODATA:
        case TOK_TEXT:
        case TOK_BYTE:
        case TOK_WORD:
        case TOK_ASCIZ:
        case TOK_ASCII:
        case TOK_ALIGN:
        case TOK_GLOBL:
        case TOK_LOCAL:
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
        case TOK_STRING:
            fprintf(out, "%s(value=\"%s\")\n", token_type_str(tok->type), tok->value.string_val ? tok->value.string_val : "(null)");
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
