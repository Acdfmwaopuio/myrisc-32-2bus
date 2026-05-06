#include "parser.h"
#include "lexer.h"
#include "preprocessor.h"
#include "disassembler.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <getopt.h>

static void print_usage(const char *prog) {
    fprintf(stderr, "用法：%s <选项>\n", prog);
    fprintf(stderr, "\n汇编模式：\n");
    fprintf(stderr, "  -i, --input   输入汇编源文件\n");
    fprintf(stderr, "  -o, --output  输出文件\n");
    fprintf(stderr, "  -f, --format  输出格式：bin(二进制) 或 hex(Verilog $readmemh)，默认 bin\n");
    fprintf(stderr, "\n反汇编模式：\n");
    fprintf(stderr, "  -d, --disasm  <hex/bin文件>  反汇编 hex 或 bin 文件\n");
    fprintf(stderr, "  -o, --output  输出汇编文本（可选，默认 stdout）\n");
    fprintf(stderr, "      --no-abi  反汇编时使用 rN 格式（默认用 ABI 名）\n");
    fprintf(stderr, "\n其他模式：\n");
    fprintf(stderr, "  --pp          仅执行预处理，输出展开后的文本（需 -i -o）\n");
    fprintf(stderr, "  --lex         仅执行词法分析，输出 Token 列表\n");
    fprintf(stderr, "  -h, --help    显示此帮助\n");
}

int main(int argc, char *argv[]) {
    const char *input_path = NULL;
    const char *output_path = NULL;
    OutputFormat format = FORMAT_BIN;
    int mode_pp = 0;
    int mode_lex = 0;
    int mode_disasm = 0;
    int disasm_no_abi = 0;

    static struct option long_options[] = {
        {"input",  required_argument, 0, 'i'},
        {"output", required_argument, 0, 'o'},
        {"format", required_argument, 0, 'f'},
        {"disasm", required_argument, 0, 'd'},
        {"no-abi", no_argument,       0, 3},
        {"pp",     no_argument,       0, 1},
        {"lex",    no_argument,       0, 2},
        {"help",   no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    int opt;
    while ((opt = getopt_long(argc, argv, "i:o:f:d:h", long_options, NULL)) != -1) {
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
            case 'd':
                input_path = optarg;
                mode_disasm = 1;
                break;
            case 1:
                mode_pp = 1;
                break;
            case 2:
                mode_lex = 1;
                break;
            case 3:
                disasm_no_abi = 1;
                break;
            case 'h':
            default:
                print_usage(argv[0]);
                return (opt == 'h') ? 0 : 1;
        }
    }

    // ======== 反汇编模式 ========
    if (mode_disasm) {
        if (!input_path) {
            fprintf(stderr, "错误：-d/--disasm 需要指定输入文件\n");
            return 1;
        }
        
        DisasmOptions dopts;
        dopts.use_abi = !disasm_no_abi;
        
        FILE *out = output_path ? fopen(output_path, "w") : stdout;
        if (!out) {
            fprintf(stderr, "错误：无法打开输出文件 '%s'\n", output_path);
            return 1;
        }
        
        int ret;
        const char *ext = strrchr(input_path, '.');
        if (ext && (strcmp(ext, ".hex") == 0 || strcmp(ext, ".txt") == 0)) {
            ret = disasm_hex_file(out, input_path, &dopts);
        } else {
            // 默认按二进制处理
            ret = disasm_bin_file(out, input_path, &dopts);
        }
        
        if (output_path) fclose(out);
        
        if (ret < 0) {
            fprintf(stderr, "反汇编失败\n");
            return 1;
        }
        
        fprintf(stderr, "反汇编完成：%d 条指令%s\n", ret,
                output_path ? " (输出至 stdout)" : "");
        return 0;
    }

    // ======== 输入文件检查 ========
    if (!input_path) {
        fprintf(stderr, "错误：必须指定输入文件（-i 汇编，或 -d 反汇编）\n\n");
        print_usage(argv[0]);
        return 1;
    }

    // --pp: 仅预处理，输出展开后的文本
    if (mode_pp) {
        if (!output_path) {
            fprintf(stderr, "错误：--pp 需要 -o 指定输出文件\n\n");
            return 1;
        }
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
