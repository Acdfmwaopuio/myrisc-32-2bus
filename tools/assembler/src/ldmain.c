// myrisc32-none-abi-ld：把若干 .mo 目标文件链接成 hex/bin。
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
    fprintf(stderr, "      --text-base N    .text 段起点（默认 0）\n");
    fprintf(stderr, "      --rodata-base N  .rodata 段起点（默认紧随 .text）\n");
    fprintf(stderr, "      --data-base N    .data 段起点（默认紧随 .rodata）\n");
    fprintf(stderr, "      --map            打印段布局与符号表\n");
    fprintf(stderr, "      --payload        这是给 bootloader 搬的载荷（不是上电镜像）：\n");
    fprintf(stderr, "                       放行「入口不在 0」，并打印入口地址与字节数\n");
    fprintf(stderr, "  -h, --help         显示此帮助\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "段间顺序固定 .text → .rodata → .data，段内按命令行给的顺序。\n");
}

// 接受 0x 十六进制和十进制
static bool parse_u32(const char *s, uint32_t *out) {
    char *end;
    unsigned long v = strtoul(s, &end, 0);
    if (end == s || *end) return false;
    *out = (uint32_t)v;
    return true;
}

// --map：多文件链接出错时最有用的一张表
static void print_map(ObjFile **objs, size_t nobj) {
    static const char *names[SEC_COUNT] = { ".text", ".rodata", ".data" };
    printf("\n段布局:\n");
    for (int si = 0; si < SEC_COUNT; si++) {
        for (size_t o = 0; o < nobj; o++) {
            const Section *s = &objs[o]->secs[si];
            if (!s->count) continue;
            printf("  %-8s 0x%08X - 0x%08X  (%6u B)  %s\n",
                   names[si], s->base, s->base + s->size, s->size, objs[o]->name);
        }
    }
}

int main(int argc, char **argv) {
    static struct option long_options[] = {
        {"output",      required_argument, 0, 'o'},
        {"format",      required_argument, 0, 'f'},
        {"entry",       required_argument, 0, 'e'},
        {"text-base",   required_argument, 0, 10},
        {"rodata-base", required_argument, 0, 11},
        {"data-base",   required_argument, 0, 12},
        {"map",         no_argument,       0, 13},
        {"payload",     no_argument,       0, 14},
        {"help",        no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    const char *out_path = NULL;
    const char *entry = "_start";
    bool hex = true;
    bool want_map = false;
    bool payload = false;
    uint32_t entry_addr = 0;
    LdOpts opts;
    memset(&opts, 0, sizeof(opts));

    int opt;
    while ((opt = getopt_long(argc, argv, "o:f:e:h", long_options, NULL)) != -1) {
        switch (opt) {
            case 'o':
                out_path = optarg;
                break;
            case 10:
            case 11:
            case 12: {
                SecId si = (opt == 10) ? SEC_TEXT
                         : (opt == 11) ? SEC_RODATA : SEC_DATA;
                if (!parse_u32(optarg, &opts.base[si])) {
                    fprintf(stderr, "错误：%s 不是合法的地址\n", optarg);
                    return 1;
                }
                opts.base_set[si] = true;
                break;
            }
            case 13:
                want_map = true;
                break;
            case 14:
                payload = true;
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

    // 入口校验必须在 ldcore_link() 之后：符号的 address 由链接里面的
    // symtab_resolve() 按「段基址 + 段内偏移」算出，链接前恒为 0。
    // 原先放在链接之前，于是 (addr != 0) 永远不成立 —— 校验形同虚设，
    // --text-base 把 _start 推离 0 时也不报错，正好漏掉它唯一要拦的情况。
    Image img = {0};
    if (ok && !ldcore_link(objs, nobj, &img, &opts)) ok = false;
    if (ok && !ldcore_check_entry(objs, nobj, entry, payload, &entry_addr))
        ok = false;

    if (ok && !(hex ? image_write_hex(&img, out_path)
                    : image_write_bin(&img, out_path))) {
        ok = false;
    }

    if (ok && payload) {
        // bootloader 要靠这三个数：往哪搬、搬多少、跳哪去。
        // 直接打出来，省得写 exe 生成脚本时还要去翻符号表。
        printf("载荷：入口 = 0x%08X  起始地址 = 0x%08X  字节数 = %zu\n",
               entry_addr, img.count ? img.addrs[0] : 0, img.count);
    }

    if (ok) {
        printf("链接完成：%zu 个目标文件 → %zu 字节\n", nobj, img.count);
        if (want_map) print_map(objs, nobj);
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
