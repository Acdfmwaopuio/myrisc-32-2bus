// 链接核心：段排布 → 符号解析 → 重定位回填 → 拼镜像。
//
// 旧路径（as 不带 -c）拿到刚编译出来的 ObjFile 就直接调 ldcore_link()，所以
// 现有全部测试从第一天起就在覆盖这段代码 —— 这正是把旧路径重实现成
// 「编译 → 内存对象 → 链接」而不是维护两条代码路径的目的。
#include "object.h"
#include "instruct_def.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// ========== 段排布 ==========
// 固定顺序 .text → .rodata → .data，各段按自己的 align 对齐。
// .text 基址为 0，所以单段程序里"段内偏移"就等于"绝对地址" —— 与引入段之前
// 的行为完全一致。
static void assign_bases(ObjFile *obj) {
    uint32_t addr = 0;
    for (int i = 0; i < SEC_COUNT; i++) {
        Section *s = &obj->secs[i];
        uint32_t a = s->align ? s->align : 4;
        addr = (addr + a - 1) & ~(a - 1);
        s->base = addr;
        addr += s->size;
    }
}

// pass2 里记的 addrs 是**段内偏移**（那时还不知道段基址），排完布以后统一
// rebase 成绝对地址，output_hex() 才是对的
static void rebase_addrs(ObjFile *obj) {
    for (int i = 0; i < SEC_COUNT; i++) {
        Section *s = &obj->secs[i];
        for (size_t n = 0; n < s->count; n++) s->addrs[n] += s->base;
    }
}

// 基址定了，符号才能从 (段, 段内偏移) 兑现成绝对地址
static void symtab_resolve(SymbolTable *st, const Section *secs) {
    for (size_t i = 0; i < st->count; i++) {
        st->entries[i].address = secs[st->entries[i].section].base
                               + st->entries[i].offset;
    }
}

// ========== 重定位 ==========
// 把指定位域换成 val。位域布局直接来自 instruct_def.h 里的联合体 —— 那是编码
// 知识的唯一事实源，链接器不自己数 bit。
static bool patch_field(Section *s, const Reloc *rel, int32_t val,
                        const char *src_file) {
    size_t   bidx = rel->bidx;
    uint32_t off  = s->addrs[bidx];     // 段内偏移，只为报错
    if (bidx + 4 > s->count) {
        fprintf(stderr, "错误：%s:%u 重定位超出段范围（段偏移 0x%X）\n",
                src_file, rel->line, off);
        return false;
    }

    InsnFormat fmt = opcode_to_format(s->bytes[bidx]);
    if (fmt == FMT_NONE) {
        fprintf(stderr, "错误：%s:%u 重定位落在非指令字节上（段偏移 0x%X）\n",
                src_file, rel->line, off);
        return false;
    }

    uint32_t w;
    memcpy(&w, s->bytes + bidx, 4);

    if (rel->type == REL_HI20) {
        if (s->bytes[bidx] != OPCODE_LUI) {
            fprintf(stderr, "错误：%s:%u HI20 重定位必须落在 lui 上\n",
                    src_file, rel->line);
            return false;
        }
        instr_lui_t i;
        i.u32 = w;
        i.fields.uimm20 = (uint32_t)val & 0xFFFFF;
        w = i.u32;
    } else if (fmt == FMT_I) {
        instr_i_t i;
        i.u32 = w;
        i.fields.simm = (uint16_t)val;
        w = i.u32;
    } else if (fmt == FMT_SW) {
        instr_sw_t i;
        i.u32 = w;
        i.fields.simm_hi4b = (uint8_t)(((uint16_t)val >> 12) & 0xF);
        i.fields.simm_lo12b = (uint16_t)val & 0xFFF;
        w = i.u32;
    } else {
        fprintf(stderr, "错误：%s:%u 重定位类型 %d 不支持该指令的编码格式\n",
                src_file, rel->line, (int)rel->type);
        return false;
    }

    memcpy(s->bytes + bidx, &w, 4);
    return true;
}

static bool apply_relocations(ObjFile *obj, const char *src_file) {
    for (int si = 0; si < SEC_COUNT; si++) {
        Section *s = &obj->secs[si];
        for (size_t r = 0; r < s->nreloc; r++) {
            Reloc *rel = &s->relocs[r];

            uint32_t S;
            if (!symtab_find(&obj->syms, rel->sym, &S)) {
                fprintf(stderr, "错误：%s:%u 未定义符号 '%s'\n",
                        src_file, rel->line, rel->sym);
                return false;
            }

            uint32_t P  = s->base + s->addrs[rel->bidx];
            uint32_t SA = S + (uint32_t)rel->addend;
            int32_t  val;

            switch (rel->type) {
                case REL_PCREL16: {
                    // 16 位有符号位移。旧代码这里是 (int16_t) 静默截断，超范围
                    // 会算出一个错地址然后跑飞 —— 现在必须是硬错误
                    int32_t d = (int32_t)SA - (int32_t)P;
                    if (d < -32768 || d > 32767) {
                        fprintf(stderr,
                                "错误：%s:%u PCREL16 溢出：S=0x%08X P=0x%08X"
                                " → %d（允许 [-32768, 32767]）\n",
                                src_file, rel->line, S, P, d);
                        return false;
                    }
                    val = d;
                    break;
                }
                case REL_HI20: {
                    uint32_t hi = (SA + 0x800) >> 12;
                    if (hi > 0xFFFFF) {
                        fprintf(stderr,
                                "错误：%s:%u HI20 溢出：S=0x%08X 超出 32 位地址空间\n",
                                src_file, rel->line, S);
                        return false;
                    }
                    val = (int32_t)hi;
                    break;
                }
                case REL_LO12: {
                    uint32_t lo = SA & 0xFFF;
                    val = (int32_t)(lo & 0x800 ? (lo | 0xFFFFF000u) : lo);
                    break;
                }
                case REL_LO16:
                    // 现状照抄：sw 走低 16 位且不符号扩展（lw 走的是 LO12）。
                    // 这是既有缺陷，见设计文档 §4.2，改它会让字节变化
                    val = (int32_t)(SA & 0xFFFF);
                    break;
                default:
                    fprintf(stderr, "错误：%s:%u 未知重定位类型 %d\n",
                            src_file, rel->line, (int)rel->type);
                    return false;
            }

            if (!patch_field(s, rel, val, src_file)) return false;
        }
    }
    return true;
}

// ========== 镜像 ==========
static bool build_image(ObjFile *obj, Image *img) {
    size_t total = 0;
    for (int i = 0; i < SEC_COUNT; i++) total += obj->secs[i].count;

    img->bytes = malloc(total ? total : 1);
    img->addrs = malloc((total ? total : 1) * sizeof(uint32_t));
    if (!img->bytes || !img->addrs) {
        fprintf(stderr, "错误：内存分配失败\n");
        image_free(img);
        return false;
    }

    size_t n = 0;
    for (int i = 0; i < SEC_COUNT; i++) {
        Section *s = &obj->secs[i];
        if (s->count) {
            memcpy(img->bytes + n, s->bytes, s->count);
            memcpy(img->addrs + n, s->addrs, s->count * sizeof(uint32_t));
            n += s->count;
        }
    }
    img->count = n;
    return true;
}

bool ldcore_link(ObjFile *obj, Image *img, const char *src_file) {
    assign_bases(obj);
    rebase_addrs(obj);
    symtab_resolve(&obj->syms, obj->secs);
    if (!apply_relocations(obj, src_file)) return false;
    return build_image(obj, img);
}
