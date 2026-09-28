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
// v1 恒有 addend = 0：现有汇编器不支持 `label + N` 这种操作数（parse_offset 和
// handle_sem_branch 都没有加法分支）。字段现在就放进结构，是为了以后加
// `sw a0, msg+4(...)` 时不用改格式版本号。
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
} Section;

// 一个编译单元的全部产物。O4 里它会被序列化成 .mo
typedef struct {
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
bool symtab_add(SymbolTable *st, const char *name, uint8_t section, uint32_t offset);
bool symtab_find(const SymbolTable *st, const char *name, uint32_t *addr);

// ========== 内存 ==========
void sections_free(ObjFile *obj);
void image_free(Image *img);

// ========== 链接核心 ==========
// 段排布 → 符号解析 → 重定位回填 → 拼镜像。
// 旧路径（as 直接出 hex）就是拿刚编译出来的 ObjFile 调它一次，所以现有全部
// 测试从第一天起就在覆盖这段代码。
bool ldcore_link(ObjFile *obj, Image *img, const char *src_file);

#endif // OBJECT_H
