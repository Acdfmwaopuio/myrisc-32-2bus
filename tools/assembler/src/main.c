#include "parser.h"
#include "lexer.h"
#include "preprocessor.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <getopt.h>

static void print_usage(const char *prog) {
    fprintf(stderr, "用法：%s -i <输入文件> -o <输出文件> [选项]\n", prog);
    fprintf(stderr, "选项:\n");
    fprintf(stderr, "  -i, --input   输入汇编源文件\n");
    fprintf(stderr, "  -o, --output  输出文件\n");
    fprintf(stderr, "  -f, --format  输出格式：bin(二进制) 或 hex(Verilog $readmemh)，默认 bin\n");
    fprintf(stderr, "  --pp          仅执行预处理，输出展开后的文本\n");
    fprintf(stderr, "  --lex         仅执行词法分析，输出 Token 列表\n");
    fprintf(stderr, "  -h, --help    显示此帮助\n");
}

int main(int argc, char *argv[]) {
    const char *input_path = NULL;
    const char *output_path = NULL;
    OutputFormat format = FORMAT_BIN;
    int mode_pp = 0;
    int mode_lex = 0;

    static struct option long_options[] = {
        {"input",  required_argument, 0, 'i'},
        {"output", required_argument, 0, 'o'},
        {"format", required_argument, 0, 'f'},
        {"pp",     no_argument,       0, 1},
        {"lex",    no_argument,       0, 2},
        {"help",   no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    int opt;
    while ((opt = getopt_long(argc, argv, "i:o:f:h", long_options, NULL)) != -1) {
        switch (opt) {
            case 'i':
                input_path = optarg;
                break;
            case 'o':
                output_path = optarg;
                break;
            case 'f':
                if (strcmp(optarg, "hex") == 0) {
                    format = FORMAT_HEX;
                } else if (strcmp(optarg, "bin") == 0) {
                    format = FORMAT_BIN;
                } else {
                    fprintf(stderr, "错误：未知格式 '%s' (支持：bin, hex)\n", optarg);
                    return 1;
                }
                break;
            case 1:
                mode_pp = 1;
                break;
            case 2:
                mode_lex = 1;
                break;
            case 'h':
            default:
                print_usage(argv[0]);
                return (opt == 'h') ? 0 : 1;
        }
    }

    if (!input_path) {
        fprintf(stderr, "错误：必须指定输入文件\n\n");
        print_usage(argv[0]);
        return 1;
    }

    // --pp: 仅预处理，输出展开后的文本
    if (mode_pp) {
        if (!output_path) {
            fprintf(stderr, "错误：--pp 需要 -o 指定输出文件\n\n");
            return 1;
        }
        // 读源文件
        FILE *in = fopen(input_path, "r");
        if (!in) {
            fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
            return 1;
        }
        fseek(in, 0, SEEK_END);
        long size = ftell(in);
        fseek(in, 0, SEEK_SET);
        char *src = malloc(size + 1);
        if (!src) { fclose(in); return 1; }
        size_t read_size = fread(src, 1, size, in);
        src[read_size] = '\0';
        fclose(in);

        PreprocessorResult pp;
        preprocessor_run(input_path, src, &pp);
        free(src);
        if (pp.has_error) {
            fprintf(stderr, "预处理错误: %s\n", pp.error_msg);
            free(pp.output);
            return 1;
        }

        FILE *out = fopen(output_path, "w");
        if (!out) {
            fprintf(stderr, "错误：无法打开输出文件 '%s'\n", output_path);
            free(pp.output);
            return 1;
        }
        fputs(pp.output, out);
        fclose(out);
        free(pp.output);
        printf("预处理完成：输出至 %s\n", output_path);
        return 0;
    }

    // --lex: 先 PP 再词法分析，输出 Token 列表
    if (mode_lex) {
        // 读源文件
        FILE *in = fopen(input_path, "r");
        if (!in) {
            fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
            return 1;
        }
        fseek(in, 0, SEEK_END);
        long size = ftell(in);
        fseek(in, 0, SEEK_SET);
        char *src = malloc(size + 1);
        if (!src) { fclose(in); return 1; }
        size_t read_size = fread(src, 1, size, in);
        src[read_size] = '\0';
        fclose(in);

        // 预处理（含注释剥离）
        PreprocessorResult pp;
        preprocessor_run(input_path, src, &pp);
        free(src);
        if (pp.has_error) {
            fprintf(stderr, "预处理错误: %s\n", pp.error_msg);
            free(pp.output);
            return 1;
        }

        FILE *out = output_path ? fopen(output_path, "w") : stdout;
        if (!out) { free(pp.output); return 1; }

        Lexer lex;
        lexer_init(&lex, pp.output);
        Token tok;
        do {
            tok = lexer_next_token(&lex);
            print_token(out, &tok);
        } while (tok.type != TOK_EOF && tok.type != TOK_ERROR);

        fclose(out);
        free(pp.output);
        printf("词法分析完成：输出至 %s\n",
               output_path ? output_path : "stdout");
        return (tok.type == TOK_ERROR) ? 1 : 0;
    }

    // 默认模式：完整汇编
    if (!output_path) {
        fprintf(stderr, "错误：必须指定输出文件\n\n");
        print_usage(argv[0]);
        return 1;
    }

    int result = parser_file(input_path, output_path, format);
    return (result == 0) ? 0 : 1;
}
