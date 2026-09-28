// myrisc32-ld：把若干 .mo 目标文件链接成 hex/bin。
//
// 段间顺序固定 .text → .rodata → .data；段内按命令行给的顺序 —— 这就是
// "指定顺序"的全部语义，不引入 linker script。
#include "object.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <getopt.h>

static void usage(const char *prog) {
    fprintf(stderr, "用法：%s [选项] file.mo...\n", prog);
    fprintf(stderr, "\n");
    fprintf(stderr, "  -o, --output FILE  输出文件（必需）\n");
    fprintf(stderr, "  -f, --format FMT   hex（默认，Verilog $readmemh）或 bin\n");
    fprintf(stderr, "  -e, --entry SYM    入口符号，默认 _start\n");
    fprintf(stderr, "  -h, --help         显示此帮助\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "段间顺序固定 .text → .rodata → .data，段内按命令行给的顺序。\n");
}

int main(int argc, char **argv) {
    static struct option long_options[] = {
        {"output", required_argument, 0, 'o'},
        {"format", required_argument, 0, 'f'},
        {"entry",  required_argument, 0, 'e'},
        {"help",   no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    const char *out_path = NULL;
    const char *entry = "_start";
    bool hex = true;

    int opt;
    while ((opt = getopt_long(argc, argv, "o:f:e:h", long_options, NULL)) != -1) {
        switch (opt) {
            case 'o':
                out_path = optarg;
                break;
            case 'f':
                if (strcmp(optarg, "hex") == 0) hex = true;
                else if (strcmp(optarg, "bin") == 0) hex = false;
                else {
                    fprintf(stderr, "错误：未知格式 '%s'（支持 hex, bin）\n", optarg);
                    return 1;
                }
                break;
            case 'e':
                entry = optarg;
                break;
            case 'h':
                usage(argv[0]);
                return 0;
            default:
                usage(argv[0]);
                return 1;
        }
    }

    if (optind >= argc) {
        fprintf(stderr, "错误：没有输入 .mo 文件\n\n");
        usage(argv[0]);
        return 1;
    }
    if (!out_path) {
        fprintf(stderr, "错误：必须用 -o 指定输出文件\n\n");
        usage(argv[0]);
        return 1;
    }

    size_t nobj = (size_t)(argc - optind);
    ObjFile **objs = calloc(nobj, sizeof(ObjFile *));
    if (!objs) {
        fprintf(stderr, "错误：内存分配失败\n");
        return 1;
    }

    bool ok = true;
    char err[512];
    for (size_t i = 0; i < nobj && ok; i++) {
        objs[i] = object_read(argv[optind + i], err, sizeof(err));
        if (!objs[i]) {
            fprintf(stderr, "错误：%s\n", err);
            ok = false;
        }
    }

    // 入口校验在链接之前：它只用符号表，不需要先排布
    if (ok && !ldcore_check_entry(objs, nobj, entry)) ok = false;

    Image img = {0};
    if (ok && !ldcore_link(objs, nobj, &img)) ok = false;

    if (ok && !(hex ? image_write_hex(&img, out_path)
                    : image_write_bin(&img, out_path))) {
        ok = false;
    }

    if (ok) {
        printf("链接完成：%zu 个目标文件 → %zu 字节\n", nobj, img.count);
        printf("\n符号表:\n");
        for (size_t i = 0; i < nobj; i++) {
            for (size_t k = 0; k < objs[i]->syms.count; k++) {
                const Symbol *y = &objs[i]->syms.entries[k];
                printf("  %-20s 0x%04X  %-7s %s\n", y->name, y->address,
                       y->global ? "GLOBAL" : "LOCAL", objs[i]->name);
            }
        }
    }

    image_free(&img);
    for (size_t i = 0; i < nobj; i++) obj_file_free(objs[i]);
    free(objs);
    return ok ? 0 : 1;
}
