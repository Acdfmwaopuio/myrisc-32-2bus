#ifndef OBJECT_H
#define OBJECT_H

// 目标代码的数据结构：段、符号、重定位、镜像。
// 这里是汇编器（parser.c）与链接器（ldcore.c）之间唯一的接口。
// O4 会再加一个 object_json.c 把它序列化成 .mo 文件。

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// ========== 段 ==========
// 枚举顺序即段的布局顺序（.text → .rodata → .data），省掉一张额外的映射表。
typedef enum { SEC_TEXT = 0, SEC_RODATA = 1, SEC_DATA = 2, SEC_COUNT = 3 } SecId;

// ========== 重定位 ==========
// addend 只由一种源语法产生：`label + N`（parser.c 的 parse_addend()）。C 编译器
// 生成 `&obj[N]`（常量下标访问数组）就靠它 —— 没有它，`lui rd, sym` /
// `addi rd, rd, sym` 这对指令只能表达 `&obj`，常量下标那部分会被整条丢掉。
//
// 回填到哪几个 bit 不由类型决定，而由"该处指令自己的编码格式"决定：链接期读
// 回填处的第 0 字节（它一定是 opcode），用 opcode_to_format() 查出来。所以
// PCREL16 在条件分支（SW 型 4/12 拆分）和 jal（I 型 bits[31:16]）里字段位置
// 不同这件事，链接器不需要知道。
typedef enum {
    REL_PCREL16,   // @label：条件分支、jal/jalr、lw/sw ... @label(...)
    REL_HI20,      // lui rd, label
    REL_LO12,      // addi rd, rs1, label；lw rd, label(rs1)
    REL_LO16,      // sw rs2, label(rs1)  ← 与 LO12 不一致的现状，见设计文档 §4.2

    // ---- PC 相对取址的一对：auipc + addi（2026-10-06，配 auipc 指令）----
    //   auipc rd, @sym      -> REL_PCREL_HI20
    //   addi  rd, rd, @sym  -> REL_PCREL_LO12
    // 两条合起来才是完整的 rd = sym：
    //   hi = (D + 0x800) >> 12            D = S + addend - P_hi
    //   lo = D - (hi << 12)               ∈ [-0x800, 0x7FF]，addi 的 16 位装得下
    //   rd = P_hi + (hi<<12) + lo = S
    //
    // ⚠ LO12 那条必须**紧跟在配对的 auipc 后面**：它要用的基址是**上一条**指令
    //   的地址（P_hi = P_lo - 4），不是它自己的。ldcore 会回看前 4 字节的 opcode
    //   硬校验，不是 auipc 就报错 —— 宁可硬错，也不要静默算出一个偏 4 字节的地址。
    //   （RISC-V 用 `%pcrel_lo(1b)` 显式指回 auipc；本汇编器没那套语法，
    //    用"必须相邻"换掉它，代价是这对指令不能被拆开。）
    REL_PCREL_HI20,
    REL_PCREL_LO12,
} RelocType;

#define MAX_SYM_LEN 64

typedef struct {
    RelocType type;
    // 段内**字节下标**（s->bytes[] 的下标），不是段内偏移。
    // 二者因为 .org 造成的空洞而不相等：`test_verilog.asm` 里 `.org 0x1000`
    // 之后第 4 条指令的段内偏移是 0x100C，字节下标却只有 12。回填要的是下标，
    // 段内偏移由 s->addrs[bidx] 得到。
    size_t    bidx;
    char      sym[MAX_SYM_LEN];
    int32_t   addend;
    uint32_t  line;                  // 源行号，只为报错
} Reloc;

// ========== 符号 ==========
// pass1 走完之前不知道段基址，所以只能先记 (段, 段内偏移)；基址定了以后由
// symtab_resolve() 兑现成绝对地址。
typedef struct {
    char name[MAX_SYM_LEN];
    uint8_t section;    // SecId
    uint32_t offset;    // 段内偏移
    uint32_t address;   // base[section] + offset
    bool global;        // 跨 .o 可见。当前没有可见性语法，一律置真（O5 加 .local）
} Symbol;

typedef struct {
    Symbol *entries;
    size_t count;
    size_t cap;
} SymbolTable;

// ========== 段（续） ==========
typedef struct {
    uint8_t *bytes;
    uint32_t *addrs;
    size_t count;
    size_t cap;
    uint32_t cursor;    // 段内游标；段切换时保存/恢复
    uint32_t size;      // pass1 量出的段范围（游标到过的最大位置）
    uint32_t base;      // 基址，链接期分配
    uint32_t align;     // 段对齐，默认 4
    Reloc *relocs;
    size_t nreloc;
    size_t capreloc;
    // .mo 里可选的 "base"：本段从哪个绝对地址起。与 LdOpts 是同一个机制，
    // 只是一个来自文件、一个来自命令行
    bool     req_base_set;
    uint32_t req_base;
} Section;

// 一个编译单元的全部产物。O4 里它会被序列化成 .mo
typedef struct {
    char        name[256];      // 来源（.s 或 .mo 路径），只为报错
    Section     secs[SEC_COUNT];
    SymbolTable syms;
} ObjFile;

// 扁平镜像：output_hex() 和 fwrite() 的输入
typedef struct {
    uint8_t *bytes;
    uint32_t *addrs;
    size_t count;
} Image;

// ========== 符号表 ==========
void symtab_init(SymbolTable *st);
void symtab_free(SymbolTable *st);
bool symtab_add(SymbolTable *st, const char *name, uint8_t section,
                uint32_t offset, bool global);
bool symtab_find(const SymbolTable *st, const char *name, uint32_t *addr);
// 只找 global 的（跨 .o 解析用）
bool symtab_find_global(const SymbolTable *st, const char *name, uint32_t *addr);

// ========== 段 ==========
// 段内偏移 → 字节下标。.org 造成的空洞使两者不等，所以需要显式换算。
bool section_index_of(const Section *s, uint32_t off, size_t *idx);

// ========== 内存 ==========
void sections_free(ObjFile *obj);
void image_free(Image *img);
// sections_free + symtab_free + free(obj) 本身
void obj_file_free(ObjFile *obj);

// ========== 镜像写出 ==========
// hex：稀疏 @ADDR 格式（Verilog $readmemh），只在地址不连续处插 @
bool image_write_hex(const Image *img, const char *path);
bool image_write_bin(const Image *img, const char *path);

// ========== .mo 读写 ==========
// 写：严格 JSON（无注释、无尾逗号、地址写成 "0x.." 字符串），保证
//     Python 的 json.loads 能直接读。
// 读：接受宽松写法（注释、0x 字面量、尾逗号、无引号键、单引号）。
bool object_write(const ObjFile *obj, const char *path, const char *src_file);
// 失败返回 NULL，并把原因写进 err
ObjFile *object_read(const char *path, char *err, size_t errcap);

// ========== 链接选项 ==========
// 段的起点。不设时 .text 从 0 起，其余段紧随前一段（各自对齐后）。
typedef struct {
    bool     base_set[SEC_COUNT];
    uint32_t base[SEC_COUNT];
} LdOpts;

// ========== 链接核心 ==========
// 段排布 → 符号解析 → 重定位回填 → 拼镜像。
// 旧路径（as 直接出 hex）就是拿"只有一个元素"的数组调它一次，所以现有全部
// 测试从第一天起就在覆盖这段代码。opts 可为 NULL（全默认基址）。
// 报错用各 .o 自己的 name 字段，所以不需要再传诊断名。
bool ldcore_link(ObjFile **objs, size_t nobj, Image *img, const LdOpts *opts);

// 入口符号校验：当前硬件复位向量硬连线到 0（rtl-design/pcptr.v:35），镜像从
// 别处启动根本跑不起来，所以入口不是 0 要报错而不是默默生成。
// entry 缺省是 "_start"；连 _start 都没有就跳过（很多测试程序只有 .org 0）。
//
// allow_nonzero：**bootloader 的载荷**（main.exe 这种）是个例外 —— 它本来就不
// 是上电直接跑的镜像，而是被 bootloader 搬到别处再跳过去的，入口当然不在 0。
// "入口必须在 0"对它没有意义，所以由 `ld --payload` 显式放行。
// addr_out 可以为 NULL；给了就回填入口符号的绝对地址（没找到就回 0）。
bool ldcore_check_entry(ObjFile **objs, size_t nobj, const char *entry,
                        bool allow_nonzero, uint32_t *addr_out);

// ========== 汇编入口 ==========
// 编译一个源文件成内存对象；失败返回 NULL 并已打印错误。
// main.c 的多输入模式就是编译出 N 个对象再调 ldcore_link。
ObjFile *parser_compile(const char *input_path);

#endif // OBJECT_H
