// 目标代码数据结构的公共操作：符号表与内存回收。
// 链接算法在 ldcore.c，序列化（.mo）在 O4 的 object_json.c。
#include "object.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// ========== 符号表 ==========
// 动态数组。原来 entries[MAX_SYMBOLS] 是定长 1024 —— 多文件链接必然超。
void symtab_init(SymbolTable *st) {
    st->entries = NULL;
    st->count = 0;
    st->cap = 0;
}

void symtab_free(SymbolTable *st) {
    free(st->entries);
    st->entries = NULL;
    st->count = 0;
    st->cap = 0;
}

bool symtab_add(SymbolTable *st, const char *name, uint8_t section,
                uint32_t offset, bool global) {
    for (size_t i = 0; i < st->count; i++) {
        if (strcmp(st->entries[i].name, name) == 0) {
            fprintf(stderr, "错误：标签 '%s' 重复定义\n", name);
            return false;
        }
    }

    if (st->count == st->cap) {
        size_t ncap = st->cap ? st->cap * 2 : 64;
        Symbol *ne = realloc(st->entries, ncap * sizeof(Symbol));
        if (!ne) {
            fprintf(stderr, "错误：内存分配失败（符号表）\n");
            return false;
        }
        st->entries = ne;
        st->cap = ncap;
    }

    strncpy(st->entries[st->count].name, name, MAX_SYM_LEN - 1);
    // strncpy 在源串不短于 n 时不补 '\0'，而这里的目标是未初始化的堆内存，
    // 所以必须自己封口，否则 strcmp 会读过界
    st->entries[st->count].name[MAX_SYM_LEN - 1] = '\0';
    st->entries[st->count].section = section;
    st->entries[st->count].offset = offset;
    st->entries[st->count].address = 0;   // 等 symtab_resolve()
    st->entries[st->count].global = global;
    st->count++;
    return true;
}

bool symtab_find(const SymbolTable *st, const char *name, uint32_t *addr) {
    for (size_t i = 0; i < st->count; i++) {
        if (strcmp(st->entries[i].name, name) == 0) {
            *addr = st->entries[i].address;
            return true;
        }
    }
    return false;
}

// 跨 .o 解析用：只认 global 的符号
bool symtab_find_global(const SymbolTable *st, const char *name, uint32_t *addr) {
    for (size_t i = 0; i < st->count; i++) {
        if (st->entries[i].global && strcmp(st->entries[i].name, name) == 0) {
            *addr = st->entries[i].address;
            return true;
        }
    }
    return false;
}

// 段内偏移 → 字节下标。读 .mo 时要把 relocs 里的偏移换算回下标。
bool section_index_of(const Section *s, uint32_t off, size_t *idx) {
    for (size_t n = 0; n < s->count; n++) {
        if (s->addrs[n] == off) { *idx = n; return true; }
    }
    return false;
}

// ========== 内存 ==========
void sections_free(ObjFile *obj) {
    for (int i = 0; i < SEC_COUNT; i++) {
        free(obj->secs[i].bytes);
        free(obj->secs[i].addrs);
        free(obj->secs[i].relocs);
        obj->secs[i].bytes = NULL;
        obj->secs[i].addrs = NULL;
        obj->secs[i].relocs = NULL;
        obj->secs[i].count = 0;
        obj->secs[i].cap = 0;
        obj->secs[i].nreloc = 0;
        obj->secs[i].capreloc = 0;
    }
}

void image_free(Image *img) {
    free(img->bytes);
    free(img->addrs);
    img->bytes = NULL;
    img->addrs = NULL;
    img->count = 0;
}

void obj_file_free(ObjFile *obj) {
    if (!obj) return;
    sections_free(obj);
    symtab_free(&obj->syms);
    free(obj);
}

// ========== 镜像写出 ==========
// 从 parser.c 搬过来的：as 和 ld 都要用，所以它属于公共层而不是汇编器。
// 稀疏输出：只在地址不连续处插 @ADDR，所以 .org 0x80000000 这种布局不需要
// 分配一整块缓冲区。
bool image_write_hex(const Image *img, const char *path) {
    FILE *out = fopen(path, "w");
    if (!out) {
        fprintf(stderr, "错误：无法打开输出文件 '%s'\n", path);
        return false;
    }

    fprintf(out, "// MyRISC-32 Hex Output (byte-level)\n");
    fprintf(out, "// Generated for $readmemh()\n");
    fprintf(out, "\n");

    for (size_t i = 0; i < img->count; i++) {
        if (i == 0 || img->addrs[i] != img->addrs[i - 1] + 1) {
            fprintf(out, "@%08X\n", (unsigned)img->addrs[i]);
        }
        fprintf(out, "%02X\n", img->bytes[i]);
    }

    fclose(out);
    return true;
}

bool image_write_bin(const Image *img, const char *path) {
    FILE *out = fopen(path, "wb");
    if (!out) {
        fprintf(stderr, "错误：无法打开输出文件 '%s'\n", path);
        return false;
    }
    if (img->count) fwrite(img->bytes, 1, img->count, out);
    fclose(out);
    return true;
}
