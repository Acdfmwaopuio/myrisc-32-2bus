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

static uint32_t align_up(uint32_t v, uint32_t a) {
    return a ? ((v + a - 1) & ~(a - 1)) : v;
}

// ========== 段排布 ==========
// 段间固定顺序 .text → .rodata → .data；段内按命令行给的 .o 顺序。
//
// 每个 .o 的段被**整体平移**：base = cursor − 段内最小偏移（不足则 0）。这样
// .o 内部由 .org 造成的相对布局原样保留，而且"段基址"仍是每段一个数 ——
// 符号地址 = base + offset、回填位置 P = base + 段内偏移，都能统一算。
//
// 单段程序（现有全部程序都是）cursor 从 0 起、段内最小偏移也是 0，于是
// base = 0 —— 与引入段之前的行为完全一致。
static void assign_bases(ObjFile **objs, size_t nobj, const LdOpts *opts) {
    // ⚠ cursor **必须跨段保留**：段间是 .text → .rodata → .data 连续排布。
    //   原来 `uint32_t cursor = 0;` 在 for(si) 里面，于是每个段都从 0 开始
    //   —— 只要程序同时有代码和 .data/.rodata（**任何用字符串字面量或全局
    //   变量的 C 程序**），两个段就都落在地址 0，build_image 按顺序追加之后
    //   后者把前者的字节覆盖掉，镜像里 0 处是字符串数据而不是 _start，
    //   一复位就执行数据。单段程序（现有手写汇编都是）cursor 仍从 0 起、
    //   base 仍是 0，行为一字不变。
    uint32_t cursor = 0;
    for (int si = 0; si < SEC_COUNT; si++) {
        if (opts && opts->base_set[si]) cursor = opts->base[si];
        for (size_t o = 0; o < nobj; o++) {
            Section *s = &objs[o]->secs[si];
            // .mo 里的 "base" 与 --*-base 是同一个机制：改本段起点
            if (s->req_base_set) cursor = s->req_base;
            cursor = align_up(cursor, s->align ? s->align : 4);

            uint32_t min_at = 0, max_end = 0;
            if (s->count) {
                min_at = s->addrs[0];
                for (size_t n = 0; n < s->count; n++) {
                    if (s->addrs[n] < min_at) min_at = s->addrs[n];
                    if (s->addrs[n] + 1 > max_end) max_end = s->addrs[n] + 1;
                }
            }
            // 段的范围取 pass1 量出的 size 与最后一个字节末端中较大者：
            // 段末尾可能只有 .org / .align 而没有实际字节
            uint32_t span = s->size > max_end ? s->size : max_end;

            s->base = (min_at < cursor) ? (cursor - min_at) : 0;
            cursor = s->base + span;
        }
    }
}

// ========== 符号解析 ==========
// 本 .o 的符号全部可见（局部的只在本 .o 内可见）；其他 .o 只看 global。
static bool find_symbol(ObjFile **objs, size_t nobj, size_t self,
                        const char *name, uint32_t *addr) {
    if (symtab_find(&objs[self]->syms, name, addr)) return true;
    for (size_t o = 0; o < nobj; o++) {
        if (o == self) continue;
        if (symtab_find_global(&objs[o]->syms, name, addr)) return true;
    }
    return false;
}

// 两个 .o 都定义了同一个 global 名字 → 报错，而不是静默先定义者胜
static bool check_duplicate_globals(ObjFile **objs, size_t nobj) {
    for (size_t a = 0; a < nobj; a++) {
        for (size_t b = a + 1; b < nobj; b++) {
            for (size_t i = 0; i < objs[a]->syms.count; i++) {
                const Symbol *sa = &objs[a]->syms.entries[i];
                if (!sa->global) continue;
                for (size_t j = 0; j < objs[b]->syms.count; j++) {
                    const Symbol *sb = &objs[b]->syms.entries[j];
                    if (sb->global && strcmp(sa->name, sb->name) == 0) {
                        fprintf(stderr,
                                "错误：符号 '%s' 在 '%s' 与 '%s' 里重复定义\n",
                                sa->name, objs[a]->name, objs[b]->name);
                        return false;
                    }
                }
            }
        }
    }
    return true;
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
                        const char *diag) {
    size_t   bidx = rel->bidx;
    uint32_t off  = s->addrs[bidx];     // 段内偏移，只为报错
    if (bidx + 4 > s->count) {
        fprintf(stderr, "错误：%s:%u 重定位超出段范围（段偏移 0x%X）\n",
                diag, rel->line, off);
        return false;
    }

    InsnFormat fmt = opcode_to_format(s->bytes[bidx]);
    if (fmt == FMT_NONE) {
        fprintf(stderr, "错误：%s:%u 重定位落在非指令字节上（段偏移 0x%X）\n",
                diag, rel->line, off);
        return false;
    }

    uint32_t w;
    memcpy(&w, s->bytes + bidx, 4);

    if (rel->type == REL_HI20) {
        if (s->bytes[bidx] != OPCODE_LUI) {
            fprintf(stderr, "错误：%s:%u HI20 重定位必须落在 lui 上\n",
                    diag, rel->line);
            return false;
        }
        instr_lui_t i;
        i.u32 = w;
        i.fields.uimm20 = (uint32_t)val & 0xFFFFF;
        w = i.u32;
    } else if (rel->type == REL_PCREL_HI20) {
        // 和 HI20 同一个位域（auipc 与 lui 编码逐位同形），只是必须落在 auipc 上。
        // 漏了这个检查的话，"lui rd, @sym" 这种写错的代码会被静默编码成一条
        // 语义完全不同的指令。
        if (s->bytes[bidx] != OPCODE_AUIPC) {
            fprintf(stderr, "错误：%s:%u PCREL_HI20 重定位必须落在 auipc 上\n",
                    diag, rel->line);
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
                diag, rel->line, (int)rel->type);
        return false;
    }

    memcpy(s->bytes + bidx, &w, 4);
    return true;
}

static bool apply_relocations(ObjFile **objs, size_t nobj, size_t self) {
    ObjFile *obj = objs[self];
    const char *diag = obj->name;       // 报错用本 .o 自己的名字
    for (int si = 0; si < SEC_COUNT; si++) {
        Section *s = &obj->secs[si];
        for (size_t r = 0; r < s->nreloc; r++) {
            Reloc *rel = &s->relocs[r];

            uint32_t S;
            if (!find_symbol(objs, nobj, self, rel->sym, &S)) {
                fprintf(stderr, "错误：%s:%u 未定义符号 '%s'\n",
                        diag, rel->line, rel->sym);
                return false;
            }

            // 此刻 addrs 还是段内偏移（rebase 在回填之后才做）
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
                                diag, rel->line, S, P, d);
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
                                diag, rel->line, S);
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
                case REL_PCREL_HI20: {
                    // auipc rd, @sym —— PC 相对的高 20 位。
                    //   D = S - P；hi = (D + 0x800) >> 12（负 D 也是算术右移取整）
                    // 20 位字段放的是补码，所以负数自然成立。
                    int32_t d = (int32_t)SA - (int32_t)P;
                    val = (int32_t)(((uint32_t)d + 0x800u) >> 12);
                    break;
                }
                case REL_PCREL_LO12: {
                    // addi rd, rd, @sym —— 配对 auipc 的低位那一半。
                    // ⚠ 基址是**上一条**指令（配对的那条 auipc）的地址，
                    //   不是本条自己的 —— 所以这对指令必须相邻。
                    //   在这里硬校验而不是信任书写顺序：错了就报错，
                    //   绝不静默算出一个偏 4 字节（甚至完全错）的地址。
                    if (rel->bidx < 4) {
                        fprintf(stderr,
                                "错误：%s:%u PC 相对低位前面没有指令"
                                "（必须紧跟在配对的 auipc 后面）\n",
                                diag, rel->line);
                        return false;
                    }
                    size_t hbidx = rel->bidx - 4;
                    if (s->bytes[hbidx] != OPCODE_AUIPC) {
                        fprintf(stderr,
                                "错误：%s:%u PC 相对低位必须紧跟在配对的 auipc 后面"
                                "（上一条的 opcode 是 0x%02X，不是 0x%02X）\n",
                                diag, rel->line, s->bytes[hbidx], OPCODE_AUIPC);
                        return false;
                    }
                    // 配对校验：那一条 auipc 上必须挂着一个 PCREL_HI20，而且
                    // **符号与 addend 要和本条完全一致**。不一致的话高 20 位和
                    // 低 12 位就是从两个不同的地址算出来的，拼起来是错的 ——
                    // 而链接器本来完全看不出来（会静默跑飞）。
                    const Reloc *hi_rel = NULL;
                    for (size_t k = 0; k < s->nreloc; k++) {
                        if (s->relocs[k].bidx == hbidx &&
                            s->relocs[k].type == REL_PCREL_HI20) { hi_rel = &s->relocs[k]; break; }
                    }
                    if (!hi_rel) {
                        fprintf(stderr,
                                "错误：%s:%u 配对的 auipc 上没有 PCREL_HI20 重定位"
                                "（高 20 位那条没写 @label？）\n", diag, rel->line);
                        return false;
                    }
                    if (hi_rel->addend != rel->addend || strcmp(hi_rel->sym, rel->sym) != 0) {
                        fprintf(stderr,
                                "错误：%s:%u PC 相对配对的高/低位不一致："
                                "auipc 是 '%s%+d'，addi 是 '%s%+d'"
                                "（两者必须同符号同 addend）\n",
                                diag, rel->line,
                                hi_rel->sym, (int)hi_rel->addend,
                                rel->sym, (int)rel->addend);
                        return false;
                    }
                    uint32_t Phi = s->base + s->addrs[hbidx];
                    int32_t  d   = (int32_t)SA - (int32_t)Phi;
                    int32_t  hi  = (d + 0x800) >> 12;
                    val = d - (hi << 12);        // 落在 [-0x800, 0x7FF]
                    break;
                }
                default:
                    fprintf(stderr, "错误：%s:%u 未知重定位类型 %d\n",
                            diag, rel->line, (int)rel->type);
                    return false;
            }

            if (!patch_field(s, rel, val, diag)) return false;
        }
    }
    return true;
}

// 回填做完以后，把段内偏移换成绝对地址，output_hex() 才是对的。
// 必须在 apply_relocations **之后** —— 否则 P 会重复加上段基址。
static void rebase_addrs(ObjFile *obj) {
    for (int i = 0; i < SEC_COUNT; i++) {
        Section *s = &obj->secs[i];
        for (size_t n = 0; n < s->count; n++) s->addrs[n] += s->base;
    }
}

// ========== 镜像 ==========
// 段间按 .text → .rodata → .data，段内按 .o 顺序。排布是地址单增的，所以直接
// 依序追加即可。
static bool build_image(ObjFile **objs, size_t nobj, Image *img) {
    size_t total = 0;
    for (size_t o = 0; o < nobj; o++)
        for (int i = 0; i < SEC_COUNT; i++) total += objs[o]->secs[i].count;

    img->bytes = malloc(total ? total : 1);
    img->addrs = malloc((total ? total : 1) * sizeof(uint32_t));
    if (!img->bytes || !img->addrs) {
        fprintf(stderr, "错误：内存分配失败\n");
        image_free(img);
        return false;
    }

    size_t n = 0;
    for (int i = 0; i < SEC_COUNT; i++) {
        for (size_t o = 0; o < nobj; o++) {
            Section *s = &objs[o]->secs[i];
            if (!s->count) continue;
            memcpy(img->bytes + n, s->bytes, s->count);
            memcpy(img->addrs + n, s->addrs, s->count * sizeof(uint32_t));
            n += s->count;
        }
    }
    img->count = n;
    return true;
}

bool ldcore_link(ObjFile **objs, size_t nobj, Image *img, const LdOpts *opts) {
    if (!check_duplicate_globals(objs, nobj)) return false;
    assign_bases(objs, nobj, opts);
    for (size_t o = 0; o < nobj; o++) symtab_resolve(&objs[o]->syms, objs[o]->secs);
    for (size_t o = 0; o < nobj; o++)
        if (!apply_relocations(objs, nobj, o)) return false;
    for (size_t o = 0; o < nobj; o++) rebase_addrs(objs[o]);
    return build_image(objs, nobj, img);
}

bool ldcore_check_entry(ObjFile **objs, size_t nobj, const char *entry,
                        bool allow_nonzero, uint32_t *addr_out) {
    uint32_t addr;
    if (addr_out) *addr_out = 0;
    if (!find_symbol(objs, nobj, 0, entry, &addr)) {
        // 默认入口 _start 缺了不报错：很多测试程序只有 .org 0 而没有 _start
        if (strcmp(entry, "_start") == 0) return true;
        fprintf(stderr, "错误：找不到入口符号 '%s'\n", entry);
        return false;
    }
    if (addr_out) *addr_out = addr;
    if (addr != 0 && !allow_nonzero) {
        fprintf(stderr,
                "错误：入口 '%s' 在 0x%08X，但硬件复位向量硬连线到 0"
                "（rtl-design/pcptr.v:35），镜像从别处启动跑不起来\n"
                "      —— 如果这是要给 bootloader 搬的载荷，加 --payload\n",
                entry, addr);
        return false;
    }
    return true;
}
