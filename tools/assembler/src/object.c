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

bool symtab_add(SymbolTable *st, const char *name, uint8_t section, uint32_t offset) {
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
