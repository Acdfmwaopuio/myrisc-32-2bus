// .mo 目标文件的读写。
//
// 写：严格 JSON —— 无注释、无尾逗号、键加引号、地址一律写成 "0x.." 字符串。
//     这样机器生成的 .mo 能被 Python 的 json.loads 直接读，主机侧工具免费可用。
// 读：接受宽松写法（注释、0x 字面量、尾逗号、无引号键、单引号），让手写的
//     .mo 舒服。
//
// 这里不引通用 JSON 解析器：嵌套深度是固定的 4 层（对象 → sections 数组 →
// 段对象 → bytes/relocs 数组），schema 完全已知。JSON 的词法本来就是正则的，
// 所以词法层是个状态机；语法层每层一个函数，读起来和 schema 一一对应，
// 报错也能精确到"哪个段的哪一项"。
#include "object.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MO_MAGIC   "MYR32O"
#define MO_VERSION 1

// ==================== 词法 ====================
typedef enum {
    JT_EOF, JT_LBRACE, JT_RBRACE, JT_LBRACK, JT_RBRACK,
    JT_COLON, JT_COMMA, JT_STRING, JT_NUMBER, JT_IDENT
} JType;

// 字符串只存"源码里的起点 + 长度"，不拷贝 —— hex 串可能很长，固定缓冲会爆。
// 需要转义时在源码缓冲里就地解码（源码是我们自己 malloc 的副本）。
typedef struct {
    JType       type;
    char       *sbeg;
    size_t      slen;
    int64_t     ival;
    size_t      line;
} JTok;

typedef struct {
    char  *p;
    size_t line;
    JTok   cur;
    char   err[256];
    bool   bad;
} JLex;

static void jerr(JLex *L, const char *fmt, const char *arg) {
    if (L->bad) return;          // 只报第一个错
    L->bad = true;
    snprintf(L->err, sizeof(L->err), fmt, arg);
}

static bool is_hex_digit(int c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static bool ident_start(int c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '.';
}
static bool ident_cont(int c) {
    return ident_start(c) || (c >= '0' && c <= '9');
}

// 状态机：跳过空白与注释 → 按首字符分派
static void jlex_next(JLex *L) {
    char *p = L->p;

    for (;;) {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') {
            if (*p == '\n') L->line++;
            p++;
        }
        if (p[0] == '/' && p[1] == '/') {            // 行注释
            while (*p && *p != '\n') p++;
            continue;
        }
        if (p[0] == '/' && p[1] == '*') {            // 块注释
            p += 2;
            while (*p && !(p[0] == '*' && p[1] == '/')) {
                if (*p == '\n') L->line++;
                p++;
            }
            if (!*p) { jerr(L, "块注释没有闭合", NULL); return; }
            p += 2;
            continue;
        }
        break;
    }

    memset(&L->cur, 0, sizeof(L->cur));
    L->cur.line = L->line;

    int c = (unsigned char)*p;
    switch (c) {
        case '\0': L->cur.type = JT_EOF;    L->p = p; return;
        case '{':  L->cur.type = JT_LBRACE; L->p = p + 1; return;
        case '}':  L->cur.type = JT_RBRACE; L->p = p + 1; return;
        case '[':  L->cur.type = JT_LBRACK; L->p = p + 1; return;
        case ']':  L->cur.type = JT_RBRACK; L->p = p + 1; return;
        case ':':  L->cur.type = JT_COLON;  L->p = p + 1; return;
        case ',':  L->cur.type = JT_COMMA;  L->p = p + 1; return;
        default: break;
    }

    // 字符串：' 或 "。只支持 \" 和 \\，其余转义直接报错（比实现全更安全）
    if (c == '"' || c == '\'') {
        int quote = c;
        char *w = p + 1;                 // 就地解码的写指针
        char *r = p + 1;
        while (*r && *r != quote) {
            if (*r == '\\') {
                r++;
                if (*r == 'n') { *w++ = '\n'; r++; continue; }
                if (*r == 't') { *w++ = '\t'; r++; continue; }
                if (*r != '"' && *r != '\'' && *r != '\\') {
                    jerr(L, "不支持的转义字符（只支持 \\\" \\\\ \\n \\t）", NULL);
                    return;
                }
                *w++ = *r++;
                continue;
            }
            if (*r == '\n') L->line++;
            *w++ = *r++;
        }
        if (!*r) { jerr(L, "字符串没有闭合", NULL); return; }
        L->cur.type = JT_STRING;
        L->cur.sbeg = p + 1;
        L->cur.slen = (size_t)(w - (p + 1));
        L->p = r + 1;
        return;
    }

    // 数字：0x 十六进制或十进制，允许前导 +/-。没有浮点 —— .mo 里全是整数
    if ((c >= '0' && c <= '9') || (c == '-' || c == '+')) {
        char *start = p;
        if (*p == '-' || *p == '+') p++;
        int base = 10;
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) { base = 16; p += 2; }
        char *digits = p;
        while (base == 16 ? is_hex_digit((unsigned char)*p) : (*p >= '0' && *p <= '9')) p++;
        if (p == digits) { jerr(L, "数字格式不对", NULL); return; }
        if (*p == '.' || *p == 'e' || *p == 'E') {
            jerr(L, ".mo 不支持浮点数", NULL);
            return;
        }
        L->cur.type = JT_NUMBER;
        L->cur.ival = (int64_t)strtoll(start, NULL, base);
        L->p = p;
        return;
    }

    // 无引号键 / 裸标识符
    if (ident_start(c)) {
        char *start = p;
        while (ident_cont((unsigned char)*p)) p++;
        L->cur.type = JT_IDENT;
        L->cur.sbeg = start;
        L->cur.slen = (size_t)(p - start);
        L->p = p;
        return;
    }

    jerr(L, "不认识的字符", NULL);
}

static void jnext(JLex *L)    { if (!L->bad) jlex_next(L); }
static bool jat(JLex *L, JType t) { return !L->bad && L->cur.type == t; }

static bool jeat(JLex *L, JType t) {
    if (!jat(L, t)) return false;
    jnext(L);
    return true;
}

static bool jexpect(JLex *L, JType t, const char *what) {
    if (jeat(L, t)) return true;
    jerr(L, "语法错误：期望", what);
    return false;
}

// 逗号是装饰：可写可不写，永不要求、也永不禁止
static void jopt_comma(JLex *L) { jeat(L, JT_COMMA); }

// 键可以是 "name" 或裸 name
static bool jkey(JLex *L, char *out, size_t cap) {
    if (!jat(L, JT_STRING) && !jat(L, JT_IDENT)) {
        jerr(L, "语法错误：期望键名", NULL);
        return false;
    }
    size_t n = L->cur.slen < cap - 1 ? L->cur.slen : cap - 1;
    memcpy(out, L->cur.sbeg, n);
    out[n] = '\0';
    jnext(L);
    return jexpect(L, JT_COLON, "':'");
}

// 值：宽松读，带引号的字符串和裸标识符都接受（`magic: MYR32O` 这种写法）
static bool jstr(JLex *L, char *out, size_t cap) {
    if (!jat(L, JT_STRING) && !jat(L, JT_IDENT)) {
        jerr(L, "语法错误：期望字符串或标识符", NULL);
        return false;
    }
    size_t n = L->cur.slen < cap - 1 ? L->cur.slen : cap - 1;
    memcpy(out, L->cur.sbeg, n);
    out[n] = '\0';
    jnext(L);
    return true;
}

// 地址既可能是 "0x1234" 字符串（严格 JSON 的唯一合法写法，也是我们写出的形式），
// 也可能是手写时的 0x1234 字面量。两种都吃。
static bool jint(JLex *L, uint32_t *out) {
    if (jat(L, JT_NUMBER)) {
        *out = (uint32_t)L->cur.ival;
        jnext(L);
        return true;
    }
    if (jat(L, JT_STRING)) {
        char tmp[32];
        size_t n = L->cur.slen < sizeof(tmp) - 1 ? L->cur.slen : sizeof(tmp) - 1;
        memcpy(tmp, L->cur.sbeg, n);
        tmp[n] = '\0';
        char *end;
        long long v = strtoll(tmp, &end, 0);
        if (end == tmp || *end) {
            jerr(L, "不是合法的数字", NULL);
            return false;
        }
        *out = (uint32_t)v;
        jnext(L);
        return true;
    }
    jerr(L, "语法错误：期望数字", NULL);
    return false;
}

// 跳过未知的值，容忍以后往格式里加字段
static bool jskip_value(JLex *L) {
    if (jat(L, JT_LBRACE) || jat(L, JT_LBRACK)) {
        int depth = 0;
        do {
            if (jat(L, JT_LBRACE) || jat(L, JT_LBRACK)) depth++;
            else if (jat(L, JT_RBRACE) || jat(L, JT_RBRACK)) depth--;
            else if (jat(L, JT_EOF)) { jerr(L, "提前遇到文件结尾", NULL); return false; }
            jnext(L);
        } while (depth > 0);
        return true;
    }
    if (jat(L, JT_STRING) || jat(L, JT_NUMBER) || jat(L, JT_IDENT)) {
        jnext(L);
        return true;
    }
    jerr(L, "语法错误：期望一个值", NULL);
    return false;
}

// ==================== 写出 ====================
static const char *reloc_name(RelocType t) {
    switch (t) {
        case REL_PCREL16: return "PCREL16";
        case REL_HI20:    return "HI20";
        case REL_LO12:    return "LO12";
        case REL_LO16:    return "LO16";
        case REL_PCREL_HI20: return "PCREL_HI20";
        case REL_PCREL_LO12: return "PCREL_LO12";
    }
    return "?";
}

static bool reloc_by_name(const char *s, RelocType *out) {
    if (!strcmp(s, "PCREL16")) { *out = REL_PCREL16; return true; }
    if (!strcmp(s, "HI20"))    { *out = REL_HI20;    return true; }
    if (!strcmp(s, "LO12"))    { *out = REL_LO12;    return true; }
    if (!strcmp(s, "LO16"))    { *out = REL_LO16;    return true; }
    if (!strcmp(s, "PCREL_HI20")) { *out = REL_PCREL_HI20; return true; }
    if (!strcmp(s, "PCREL_LO12")) { *out = REL_PCREL_LO12; return true; }
    return false;
}

static bool sec_has_symbols(const ObjFile *obj, int si) {
    for (size_t i = 0; i < obj->syms.count; i++)
        if (obj->syms.entries[i].section == si) return true;
    return false;
}

static void write_hex(FILE *f, const uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        // 折行必须是 JSON 的转义换行，不能是裸换行 —— 裸控制字符会让
        // json.loads 直接报错，而转义后的 \n 在 hex 解析时被当空白跳过
        if (i && i % 16 == 0) fputs("\\n            ", f);
        else if (i) fputc(' ', f);
        fprintf(f, "%02X", b[i]);
    }
}

bool object_write(const ObjFile *obj, const char *path, const char *src_file) {
    FILE *f = fopen(path, "w");
    if (!f) {
        fprintf(stderr, "错误：无法打开输出文件 '%s'\n", path);
        return false;
    }

    fputs("{\n", f);
    fprintf(f, "  \"magic\": \"%s\",\n", MO_MAGIC);
    fprintf(f, "  \"version\": %d,\n", MO_VERSION);
    fprintf(f, "  \"file\": \"%s\",\n", src_file);
    fputs("  \"sections\": [", f);

    bool first_sec = true;
    for (int si = 0; si < SEC_COUNT; si++) {
        const Section *s = &obj->secs[si];
        if (!s->count && !s->nreloc && !sec_has_symbols(obj, si)) continue;

        fprintf(f, "%s\n    {\n", first_sec ? "" : ",");
        first_sec = false;

        // 段名。枚举顺序就是布局顺序，所以这里直接查表
        static const char *names[SEC_COUNT] = { ".text", ".rodata", ".data" };
        fprintf(f, "      \"name\": \"%s\",\n", names[si]);
        fprintf(f, "      \"align\": %u,\n", s->align ? s->align : 4);
        // 段起点。汇编器自己不会设（命令行 --*-base 才是常规做法），
        // 但手写的 .mo 可以用它把一段钉在固定地址
        if (s->req_base_set)
            fprintf(f, "      \"base\": \"0x%X\",\n", s->req_base);

        // 字节碎片：地址连续的一段写成一个 { at, hex }
        fputs("      \"bytes\": [", f);
        bool first_frag = true;
        for (size_t n = 0; n < s->count; ) {
            size_t start = n;
            while (n + 1 < s->count && s->addrs[n + 1] == s->addrs[n] + 1) n++;
            n++;
            fprintf(f, "%s\n        { \"at\": \"0x%X\", \"hex\": \"",
                    first_frag ? "" : ",", s->addrs[start]);
            first_frag = false;
            write_hex(f, s->bytes + start, n - start);
            fputs("\" }", f);
        }
        fputs(first_frag ? "],\n" : "\n      ],\n", f);

        // 符号：位置只写一遍
        fputs("      \"labels\": {", f);
        bool first_sym = true;
        for (size_t i = 0; i < obj->syms.count; i++) {
            const Symbol *y = &obj->syms.entries[i];
            if (y->section != si) continue;
            fprintf(f, "%s\"%s\": \"0x%X\"", first_sym ? "" : ", ", y->name, y->offset);
            first_sym = false;
        }
        fputs("},\n", f);

        // 可见性只是名字的属性，不重复写偏移
        fputs("      \"global\": [", f);
        bool first_g = true;
        for (size_t i = 0; i < obj->syms.count; i++) {
            const Symbol *y = &obj->syms.entries[i];
            if (y->section != si || !y->global) continue;
            fprintf(f, "%s\"%s\"", first_g ? "" : ", ", y->name);
            first_g = false;
        }
        fputs("],\n", f);

        // 重定位。注意第二个元素是**段内偏移**（内存里存的是字节下标）
        fputs("      \"relocs\": [", f);
        for (size_t r = 0; r < s->nreloc; r++) {
            const Reloc *rel = &s->relocs[r];
            fprintf(f, "%s\n        [ \"%s\", \"0x%X\", \"%s\", \"%d\", %u ]",
                    r ? "," : "", reloc_name(rel->type),
                    s->addrs[rel->bidx], rel->sym, rel->addend, rel->line);
        }
        fputs(s->nreloc ? "\n      ]\n    }" : "]\n    }", f);
    }

    fputs(first_sec ? "]\n}\n" : "\n  ]\n}\n", f);
    fclose(f);
    return true;
}

// ==================== 读入 ====================
typedef struct {
    uint32_t at;
    uint8_t *bytes;
    size_t   len;
    size_t   cap;
} Frag;

typedef struct {
    RelocType type;
    uint32_t  at;
    char      sym[MAX_SYM_LEN];
    int32_t   addend;
    uint32_t  line;
} RawReloc;

static bool sec_append(Section *s, uint8_t b, uint32_t off) {
    if (s->count == s->cap) {
        size_t ncap = s->cap ? s->cap * 2 : 4096;
        uint8_t *nb = realloc(s->bytes, ncap);
        if (!nb) return false;
        s->bytes = nb;
        uint32_t *na = realloc(s->addrs, ncap * sizeof(uint32_t));
        if (!na) return false;
        s->addrs = na;
        s->cap = ncap;
    }
    s->bytes[s->count] = b;
    s->addrs[s->count] = off;
    s->count++;
    return true;
}

// 当前 STRING token 里的 hex → 追加进碎片。
// 直接从 token 解，不经过固定缓冲 —— 一个 64KB 的碎片有 20 万字符，
// 任何 sizeof 固定的 char[] 都会被截断
static bool frag_hex(JLex *L, Frag *fr) {
    if (!jat(L, JT_STRING)) {
        jerr(L, "hex 必须是字符串", NULL);
        return false;
    }
    int hv = -1;
    for (size_t i = 0; i < L->cur.slen; i++) {
        char c = L->cur.sbeg[i];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') continue;
        if (!is_hex_digit((unsigned char)c)) {
            jerr(L, "hex 串里有非十六进制字符", NULL);
            return false;
        }
        int v = (c <= '9') ? c - '0' : (c | 0x20) - 'a' + 10;
        if (hv < 0) {
            hv = v;
            continue;
        }
        if (fr->len == fr->cap) {
            size_t ncap = fr->cap ? fr->cap * 2 : 256;
            uint8_t *nb = realloc(fr->bytes, ncap);
            if (!nb) {
                jerr(L, "内存分配失败", NULL);
                return false;
            }
            fr->bytes = nb;
            fr->cap = ncap;
        }
        fr->bytes[fr->len++] = (uint8_t)((hv << 4) | v);
        hv = -1;
    }
    if (hv >= 0) {
        jerr(L, "hex 串的长度是奇数", NULL);
        return false;
    }
    jnext(L);
    return true;
}

static bool mark_global(ObjFile *obj, int si, const char *name) {
    for (size_t i = 0; i < obj->syms.count; i++) {
        Symbol *y = &obj->syms.entries[i];
        if (y->section == si && strcmp(y->name, name) == 0) {
            y->global = true;
            return true;
        }
    }
    return false;
}

static bool p_bytes(JLex *L, Section *s) {
    if (!jexpect(L, JT_LBRACK, "bytes 数组")) return false;
    jopt_comma(L);

    Frag *frags = NULL;
    size_t nf = 0, capf = 0;
    bool ok = true;

    while (!L->bad && !jat(L, JT_RBRACK)) {
        if (!jexpect(L, JT_LBRACE, "字节碎片对象")) { ok = false; break; }

        Frag fr;
        memset(&fr, 0, sizeof(fr));
        bool have_at = false, have_hex = false;

        jopt_comma(L);
        while (!jat(L, JT_RBRACE) && !L->bad) {
            char key[64];
            if (!jkey(L, key, sizeof(key))) { ok = false; break; }
            if (!strcmp(key, "at")) {
                if (!jint(L, &fr.at)) { ok = false; break; }
                have_at = true;
            } else if (!strcmp(key, "hex")) {
                if (!frag_hex(L, &fr)) { ok = false; break; }
                have_hex = true;
            } else {
                if (!jskip_value(L)) { ok = false; break; }
            }
            jopt_comma(L);
        }
        if (ok && !jeat(L, JT_RBRACE)) {
            jerr(L, "字节碎片对象没有闭合", NULL);
            ok = false;
        }
        jopt_comma(L);

        if (ok && (!have_at || !have_hex)) {
            jerr(L, "字节碎片缺少 at 或 hex", NULL);
            ok = false;
        }
        if (!ok) {
            free(fr.bytes);
            break;
        }

        if (nf == capf) {
            capf = capf ? capf * 2 : 8;
            Frag *nfr = realloc(frags, capf * sizeof(Frag));
            if (!nfr) {
                free(fr.bytes);
                jerr(L, "内存分配失败", NULL);
                ok = false;
                break;
            }
            frags = nfr;
        }
        frags[nf++] = fr;
    }
    if (ok && !jeat(L, JT_RBRACK)) {
        jerr(L, "bytes 数组没有闭合", NULL);
        ok = false;
    }

    // 按 at 排序后依次追加（手写文件里碎片可能不按顺序）
    for (size_t i = 0; ok && i + 1 < nf; i++) {
        for (size_t j = i + 1; j < nf; j++) {
            if (frags[j].at < frags[i].at) {
                Frag t = frags[i];
                frags[i] = frags[j];
                frags[j] = t;
            }
        }
    }
    for (size_t i = 0; ok && i < nf; i++) {
        for (size_t k = 0; k < frags[i].len; k++) {
            if (!sec_append(s, frags[i].bytes[k], frags[i].at + (uint32_t)k)) {
                jerr(L, "内存分配失败", NULL);
                ok = false;
                break;
            }
        }
        free(frags[i].bytes);
    }
    if (!ok) {
        for (size_t i = 0; i < nf; i++) free(frags[i].bytes);
    }
    free(frags);
    return ok && !L->bad;
}

static bool p_labels(JLex *L, ObjFile *obj, int si) {
    if (!jexpect(L, JT_LBRACE, "labels 对象")) return false;
    jopt_comma(L);
    while (!jat(L, JT_RBRACE) && !L->bad) {
        char name[MAX_SYM_LEN];
        uint32_t off = 0;
        if (!jstr(L, name, sizeof(name))) break;
        // labels 里每一项是"名字: 偏移"的键值对，冒号别漏
        if (!jexpect(L, JT_COLON, "':'")) break;
        if (!jint(L, &off)) break;
        // 先一律按局部登记，等 global 数组来标记
        if (!symtab_add(&obj->syms, name, (uint8_t)si, off, false)) {
            jerr(L, "符号重复定义", NULL);
            break;
        }
        jopt_comma(L);
    }
    return jeat(L, JT_RBRACE) && !L->bad;
}

static bool p_global(JLex *L, ObjFile *obj, int si) {
    if (!jexpect(L, JT_LBRACK, "global 数组")) return false;
    jopt_comma(L);
    const char *pend = NULL;
    (void)pend;
    while (!jat(L, JT_RBRACK) && !L->bad) {
        char name[MAX_SYM_LEN];
        if (!jstr(L, name, sizeof(name))) break;
        if (!mark_global(obj, si, name)) {
            jerr(L, "global 里的名字没有在 labels 里定义", NULL);
            break;
        }
        jopt_comma(L);
    }
    return jeat(L, JT_RBRACK) && !L->bad;
}

static bool p_relocs(JLex *L, Section *s, RawReloc **out, size_t *nout) {
    if (!jexpect(L, JT_LBRACK, "relocs 数组")) return false;
    jopt_comma(L);

    RawReloc *arr = NULL;
    size_t n = 0, cap = 0;
    while (!jat(L, JT_RBRACK) && !L->bad) {
        // 每一项是 [ 类型, 偏移, 符号, addend, line? ]
        if (!jexpect(L, JT_LBRACK, "重定位项")) break;
        RawReloc r;
        memset(&r, 0, sizeof(r));
        char tname[32];
        if (!jstr(L, tname, sizeof(tname))) break;
        if (!reloc_by_name(tname, &r.type)) { jerr(L, "不认识的段内重定位类型", NULL); break; }
        jopt_comma(L);
        if (!jint(L, &r.at)) break;
        jopt_comma(L);
        if (!jstr(L, r.sym, sizeof(r.sym))) break;
        jopt_comma(L);
        uint32_t ad = 0;
        if (!jint(L, &ad)) break;
        r.addend = (int32_t)ad;
        jopt_comma(L);
        if (jat(L, JT_NUMBER) || jat(L, JT_STRING)) {     // line 可选
            if (!jint(L, &r.line)) break;
            jopt_comma(L);
        }
        if (!jeat(L, JT_RBRACK)) { jerr(L, "重定位项没有闭合", NULL); break; }
        jopt_comma(L);

        if (n == cap) {
            cap = cap ? cap * 2 : 8;
            RawReloc *na = realloc(arr, cap * sizeof(RawReloc));
            if (!na) { jerr(L, "内存分配失败", NULL); break; }
            arr = na;
        }
        arr[n++] = r;
    }
    if (!jeat(L, JT_RBRACK) && !L->bad) jerr(L, "relocs 数组没有闭合", NULL);

    (void)s;
    *out = arr;
    *nout = n;
    return !L->bad;
}

static bool p_section(JLex *L, ObjFile *obj) {
    if (!jexpect(L, JT_LBRACE, "段对象")) return false;

    int si = -1;
    Section *s = NULL;
    RawReloc *rels = NULL;
    size_t nrel = 0;

    jopt_comma(L);
    while (!jat(L, JT_RBRACE) && !L->bad) {
        char key[64];
        if (!jkey(L, key, sizeof(key))) break;

        if (!strcmp(key, "name")) {
            char name[32];
            if (!jstr(L, name, sizeof(name))) break;
            if (!strcmp(name, ".text"))        si = SEC_TEXT;
            else if (!strcmp(name, ".rodata")) si = SEC_RODATA;
            else if (!strcmp(name, ".data"))   si = SEC_DATA;
            else { jerr(L, "不认识的段名（只支持 .text/.rodata/.data）", NULL); break; }
            s = &obj->secs[si];
        } else if (!strcmp(key, "align")) {
            uint32_t a = 4;
            if (!jint(L, &a)) break;
            if (s) s->align = a;
        } else if (!strcmp(key, "base")) {
            if (!s) { jerr(L, "base 必须出现在 name 之后", NULL); break; }
            uint32_t b = 0;
            if (!jint(L, &b)) break;
            s->req_base_set = true;
            s->req_base = b;
        } else if (!strcmp(key, "bytes")) {
            if (!s) { jerr(L, "bytes 必须出现在 name 之后", NULL); break; }
            if (!p_bytes(L, s)) break;
        } else if (!strcmp(key, "labels")) {
            if (si < 0) { jerr(L, "labels 必须出现在 name 之后", NULL); break; }
            if (!p_labels(L, obj, si)) break;
        } else if (!strcmp(key, "global")) {
            if (si < 0) { jerr(L, "global 必须出现在 name 之后", NULL); break; }
            if (!p_global(L, obj, si)) break;
        } else if (!strcmp(key, "relocs")) {
            if (!s) { jerr(L, "relocs 必须出现在 name 之后", NULL); break; }
            if (!p_relocs(L, s, &rels, &nrel)) break;
        } else {
            if (!jskip_value(L)) break;
        }
        jopt_comma(L);
    }
    if (!jeat(L, JT_RBRACE) && !L->bad) jerr(L, "段对象没有闭合", NULL);

    // 段读完之后才能把重定位的"段内偏移"换算成"字节下标" ——
    // .org 造成的空洞使两者不等，而且 relocs 可能写在 bytes 之前
    if (!L->bad && s) {
        for (size_t i = 0; i < nrel; i++) {
            size_t bidx;
            if (!section_index_of(s, rels[i].at, &bidx)) {
                jerr(L, "重定位指向的偏移上没有字节", NULL);
                break;
            }
            if (s->nreloc == s->capreloc) {
                size_t ncap = s->capreloc ? s->capreloc * 2 : 16;
                Reloc *nr = realloc(s->relocs, ncap * sizeof(Reloc));
                if (!nr) { jerr(L, "内存分配失败", NULL); break; }
                s->relocs = nr;
                s->capreloc = ncap;
            }
            Reloc *d = &s->relocs[s->nreloc++];
            d->type = rels[i].type;
            d->bidx = bidx;
            strncpy(d->sym, rels[i].sym, MAX_SYM_LEN - 1);
            d->sym[MAX_SYM_LEN - 1] = '\0';
            d->addend = rels[i].addend;
            d->line = rels[i].line;
        }
        // 段的 size = 最大末端，供链接期算段范围
        for (size_t n = 0; n < s->count; n++)
            if (s->addrs[n] + 1 > s->size) s->size = s->addrs[n] + 1;
    }
    free(rels);
    return !L->bad;
}

static bool p_sections(JLex *L, ObjFile *obj) {
    if (!jexpect(L, JT_LBRACK, "sections 数组")) return false;
    jopt_comma(L);
    while (!jat(L, JT_RBRACK) && !L->bad) {
        if (!p_section(L, obj)) return false;
        jopt_comma(L);
    }
    return jeat(L, JT_RBRACK) && !L->bad;
}

static bool p_root(JLex *L, ObjFile *obj, bool *have_magic, bool *have_version) {
    if (!jexpect(L, JT_LBRACE, "顶层对象")) return false;
    jopt_comma(L);
    while (!jat(L, JT_RBRACE) && !L->bad) {
        char key[64];
        if (!jkey(L, key, sizeof(key))) break;

        if (!strcmp(key, "magic")) {
            char v[32];
            if (!jstr(L, v, sizeof(v))) break;
            if (strcmp(v, MO_MAGIC) != 0) { jerr(L, "不是 MyRISC-32 目标文件（magic 不匹配）", NULL); break; }
            *have_magic = true;
        } else if (!strcmp(key, "version")) {
            uint32_t v = 0;
            if (!jint(L, &v)) break;
            if (v != MO_VERSION) { jerr(L, "目标文件版本不支持（本工具只认 1）", NULL); break; }
            *have_version = true;
        } else if (!strcmp(key, "sections")) {
            if (!p_sections(L, obj)) break;
        } else {
            if (!jskip_value(L)) break;
        }
        jopt_comma(L);
    }
    return jeat(L, JT_RBRACE) && !L->bad;
}

ObjFile *object_read(const char *path, char *err, size_t errcap) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        snprintf(err, errcap, "无法打开 '%s'", path);
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 0) { fclose(f); snprintf(err, errcap, "读取 '%s' 失败", path); return NULL; }

    char *src = malloc((size_t)sz + 1);
    if (!src) { fclose(f); snprintf(err, errcap, "内存分配失败"); return NULL; }
    size_t got = fread(src, 1, (size_t)sz, f);
    src[got] = '\0';
    fclose(f);

    ObjFile *obj = calloc(1, sizeof(ObjFile));
    if (!obj) { free(src); snprintf(err, errcap, "内存分配失败"); return NULL; }
    // 报错要用它，所以必须有值
    snprintf(obj->name, sizeof(obj->name), "%s", path);
    symtab_init(&obj->syms);
    for (int i = 0; i < SEC_COUNT; i++) obj->secs[i].align = 4;

    JLex L;
    memset(&L, 0, sizeof(L));
    L.p = src;
    L.line = 1;
    jlex_next(&L);

    bool have_magic = false, have_version = false;
    bool ok = p_root(&L, obj, &have_magic, &have_version);

    if (!L.bad && !have_magic)   jerr(&L, "缺少 magic", NULL);
    if (!L.bad && !have_version) jerr(&L, "缺少 version", NULL);

    if (L.bad || !ok) {
        snprintf(err, errcap, "%s:%zu: %s", path, L.line, L.err);
        sections_free(obj);
        symtab_free(&obj->syms);
        free(obj);
        free(src);
        return NULL;
    }

    free(src);
    return obj;
}
