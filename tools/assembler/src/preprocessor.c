#include "preprocessor.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

// ========== 内部上下文 ==========

typedef struct {
    PpMacroTable *macros;    // 共享宏表
    PpCondStack cond;        // 条件栈（单文件内）
    char *output;            // 累积输出
    size_t output_len;
    size_t output_cap;
    char dir[512];           // 当前源文件所在目录
    int include_depth;
    bool has_error;
    char error_msg[1024];
    int line_num;            // 当前行号（调试用）
} PpContext;

// ========== 工具函数 ==========

static void get_dir(const char *filepath, char *dir, size_t dir_size) {
    const char *slash = strrchr(filepath, '/');
    if (slash) {
        size_t len = slash - filepath;
        if (len >= dir_size) len = dir_size - 1;
        strncpy(dir, filepath, len);
        dir[len] = '\0';
    } else {
        dir[0] = '.';
        dir[1] = '\0';
    }
}

static void trim_leading(char *line) {
    char *p = line;
    while (*p && isspace((unsigned char)*p)) p++;
    if (p != line) memmove(line, p, strlen(p) + 1);
}

static void trim_trailing(char *line) {
    size_t len = strlen(line);
    while (len > 0 && isspace((unsigned char)line[len - 1]))
        line[--len] = '\0';
}

// ========== 输出缓冲 ==========

static void out_putc(PpContext *ctx, char c) {
    if (ctx->output_len + 2 > ctx->output_cap) {
        ctx->output_cap *= 2;
        ctx->output = realloc(ctx->output, ctx->output_cap);
    }
    ctx->output[ctx->output_len++] = c;
}

static void out_puts(PpContext *ctx, const char *s) {
    while (*s) out_putc(ctx, *s++);
}

static void out_line(PpContext *ctx, const char *line) {
    out_puts(ctx, line);
    out_putc(ctx, '\n');
}

// ========== 宏表操作 ==========

static PpMacro *macro_find(PpContext *ctx, const char *name) {
    for (size_t i = 0; i < ctx->macros->count; i++) {
        if (ctx->macros->entries[i].defined &&
            strcmp(ctx->macros->entries[i].name, name) == 0) {
            return &ctx->macros->entries[i];
        }
    }
    return NULL;
}

static void macro_define(PpContext *ctx, const char *name, const char *value) {
    // 如果已存在则覆盖
    for (size_t i = 0; i < ctx->macros->count; i++) {
        if (strcmp(ctx->macros->entries[i].name, name) == 0) {
            strncpy(ctx->macros->entries[i].value, value,
                    PP_MAX_VALUE - 1);
            ctx->macros->entries[i].value[PP_MAX_VALUE - 1] = '\0';
            ctx->macros->entries[i].defined = true;
            return;
        }
    }
    // 新增
    if (ctx->macros->count >= PP_MAX_MACROS) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "宏表溢出 (max %d)", PP_MAX_MACROS);
        ctx->has_error = true;
        return;
    }
    PpMacro *m = &ctx->macros->entries[ctx->macros->count++];
    strncpy(m->name, name, PP_MAX_NAME - 1);
    m->name[PP_MAX_NAME - 1] = '\0';
    strncpy(m->value, value, PP_MAX_VALUE - 1);
    m->value[PP_MAX_VALUE - 1] = '\0';
    m->defined = true;
}

static void macro_undef(PpContext *ctx, const char *name) {
    for (size_t i = 0; i < ctx->macros->count; i++) {
        if (strcmp(ctx->macros->entries[i].name, name) == 0) {
            ctx->macros->entries[i].defined = false;
            return;
        }
    }
}

// ========== 条件栈 ==========

static bool is_active(PpContext *ctx) {
    if (ctx->cond.depth == 0) return true;
    return ctx->cond.stack[ctx->cond.depth - 1] == COND_ACTIVE;
}

static void cond_push(PpContext *ctx, PpCondState state) {
    if (ctx->cond.depth >= PP_MAX_DEPTH) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "条件嵌套过深 (max %d)", PP_MAX_DEPTH);
        ctx->has_error = true;
        return;
    }
    ctx->cond.stack[ctx->cond.depth++] = state;
}

static void cond_pop(PpContext *ctx) {
    if (ctx->cond.depth == 0) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "多余的 #endif (行 %d)", ctx->line_num);
        ctx->has_error = true;
        return;
    }
    ctx->cond.depth--;
}

// ========== 宏替换 ==========

static void substitute_line(PpContext *ctx, const char *line) {
    // Token 式宏替换：逐字扫描，遇到完整的宏名才替换
    char result[PP_MAX_LINE * 2];
    size_t ri = 0;
    const char *p = line;

    while (*p) {
        if (isalnum((unsigned char)*p) || *p == '_') {
            // 读取一个可能的宏名
            char word[PP_MAX_NAME];
            size_t wi = 0;
            while ((isalnum((unsigned char)*p) || *p == '_') && wi < PP_MAX_NAME - 1)
                word[wi++] = *p++;
            word[wi] = '\0';

            PpMacro *m = macro_find(ctx, word);
            if (m) {
                size_t vlen = strlen(m->value);
                if (ri + vlen < sizeof(result)) {
                    memcpy(result + ri, m->value, vlen);
                    ri += vlen;
                }
            } else {
                if (ri + wi < sizeof(result)) {
                    memcpy(result + ri, word, wi);
                    ri += wi;
                }
            }
        } else {
            if (ri < sizeof(result) - 1)
                result[ri++] = *p;
            p++;
        }
    }
    result[ri] = '\0';
    out_line(ctx, result);
}

// ========== 指令处理 ==========

// 从引号中提取路径：#"foo.asm" → foo.asm
static void extract_include_path(const char *line, char *path, size_t path_size) {
    const char *q1 = strchr(line, '"');
    if (!q1) { path[0] = '\0'; return; }
    const char *q2 = strchr(q1 + 1, '"');
    if (!q2) { path[0] = '\0'; return; }
    size_t len = q2 - q1 - 1;
    if (len >= path_size) len = path_size - 1;
    strncpy(path, q1 + 1, len);
    path[len] = '\0';
}

// ========== 注释剥离 ==========

static char *strip_comments(const char *src) {
    // 返回新分配的内存，注释替换为空格
    char *out = malloc(strlen(src) + 1);
    if (!out) return NULL;
    const char *p = src;
    char *q = out;

    while (*p) {
        if (p[0] == '/' && p[1] == '/') {
            // 单行注释直到行尾
            *q++ = ' '; *q++ = ' '; // 保持长度
            p += 2;
            while (*p && *p != '\n') {
                *q++ = ' ';
                p++;
            }
        } else if (p[0] == '/' && p[1] == '*') {
            // 多行注释
            *q++ = ' '; *q++ = ' ';
            p += 2;
            while (*p && !(p[0] == '*' && p[1] == '/')) {
                *q++ = (*p == '\n') ? '\n' : ' ';
                p++;
            }
            if (*p) {
                *q++ = ' '; // *
                *q++ = ' '; // /
                p += 2;
            }
        } else {
            *q++ = *p++;
        }
    }
    *q = '\0';
    return out;
}

// 递归处理的内部入口
static void pp_process_source(PpContext *ctx, const char *src, const char *display_name);

static void pp_include(PpContext *ctx, const char *line) {
    char rel_path[512];
    extract_include_path(line, rel_path, sizeof(rel_path));
    if (rel_path[0] == '\0') {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "#include 格式错误 (行 %d)", ctx->line_num);
        ctx->has_error = true;
        return;
    }

    if (ctx->include_depth >= PP_MAX_INCLUDE) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "#include 嵌套过深 (max %d)", PP_MAX_INCLUDE);
        ctx->has_error = true;
        return;
    }

    // 拼接完整路径
    char full_path[1024];
    snprintf(full_path, sizeof(full_path), "%s/%s", ctx->dir, rel_path);

    FILE *f = fopen(full_path, "r");
    if (!f) {
        // 也尝试当前目录
        snprintf(full_path, sizeof(full_path), "%s", rel_path);
        f = fopen(full_path, "r");
    }
    if (!f) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                 "无法打开 #include 文件 '%s'", rel_path);
        ctx->has_error = true;
        return;
    }

    fseek(f, 0, SEEK_END);
    long fsize = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *content = malloc(fsize + 1);
    if (!content) { fclose(f); ctx->has_error = true; return; }
    size_t rsize = fread(content, 1, fsize, f);
    content[rsize] = '\0';
    fclose(f);

    ctx->include_depth++;
    // 保存当前目录，切换到 include 文件所在目录
    char saved_dir[512];
    strncpy(saved_dir, ctx->dir, sizeof(saved_dir) - 1);
    saved_dir[sizeof(saved_dir) - 1] = '\0';
    get_dir(full_path, ctx->dir, sizeof(ctx->dir));

    pp_process_source(ctx, content, full_path);

    // 恢复目录
    strncpy(ctx->dir, saved_dir, sizeof(ctx->dir) - 1);
    ctx->dir[sizeof(ctx->dir) - 1] = '\0';
    ctx->include_depth--;

    free(content);
    if (ctx->has_error) return;
}

static void pp_process_source(PpContext *ctx, const char *src, const char *display_name) {
    (void)display_name;

    // 先剥离注释：// 和 /* */ 全部替换为空格
    char *clean = strip_comments(src);
    if (!clean) {
        snprintf(ctx->error_msg, sizeof(ctx->error_msg), "内存分配失败");
        ctx->has_error = true;
        return;
    }
    const char *process_src = clean;

    char line[PP_MAX_LINE];
    size_t li = 0;
    int saved_line = ctx->line_num;

    for (const char *p = process_src; *p; p++) {
        if (*p == '\n' || (*p == '\r')) {
            if (*p == '\r' && *(p + 1) == '\n') p++; // CRLF
            line[li] = '\0';
            li = 0;
            ctx->line_num++;

            // 处理该行
            trim_leading(line);

            if (line[0] == '#') {
                // 预处理指令
                // 如果当前不在活跃区域，只处理 #ifdef/#ifndef/#else/#endif
                if (!is_active(ctx)) {
                    if (strncmp(line, "#ifdef", 6) == 0 && isspace((unsigned char)line[6]))
                        cond_push(ctx, COND_SKIPPING);
                    else if (strncmp(line, "#ifndef", 7) == 0 && isspace((unsigned char)line[7]))
                        cond_push(ctx, COND_SKIPPING);
                    else if (strncmp(line, "#else", 5) == 0)
                        cond_push(ctx, COND_SKIPPING);
                    else if (strncmp(line, "#endif", 6) == 0)
                        cond_pop(ctx);
                    continue;
                }

                // 活跃区域内的指令
                char directive[32];
                char arg_line[PP_MAX_LINE];
                if (sscanf(line, "#%31s %[^\n]", directive, arg_line) >= 1) {
                    if (strcmp(directive, "include") == 0) {
                        pp_include(ctx, line);
                        if (ctx->has_error) return;
                    } else if (strcmp(directive, "define") == 0) {
                        char mname[PP_MAX_NAME];
                        char mval[PP_MAX_VALUE] = "";
                        // #define FOO val
                        const char *rest = line + 7; // skip "#define"
                        while (*rest && isspace((unsigned char)*rest)) rest++;
                        char *sp = strchr(rest, ' ');
                        if (sp) {
                            size_t nlen = sp - rest;
                            if (nlen >= PP_MAX_NAME) nlen = PP_MAX_NAME - 1;
                            strncpy(mname, rest, nlen);
                            mname[nlen] = '\0';
                            while (*sp && isspace((unsigned char)*sp)) sp++;
                            strncpy(mval, sp, PP_MAX_VALUE - 1);
                            mval[PP_MAX_VALUE - 1] = '\0';
                        } else {
                            strncpy(mname, rest, PP_MAX_NAME - 1);
                            mname[PP_MAX_NAME - 1] = '\0';
                        }
                        trim_trailing(mval);
                        macro_define(ctx, mname, mval);
                        if (ctx->has_error) return;
                    } else if (strcmp(directive, "undef") == 0) {
                        trim_trailing(arg_line);
                        // 可能有注释，只取第一个单词
                        char *sp = strchr(arg_line, ' ');
                        if (sp) *sp = '\0';
                        trim_trailing(arg_line);
                        macro_undef(ctx, arg_line);
                    } else if (strcmp(directive, "ifdef") == 0) {
                        trim_trailing(arg_line);
                        cond_push(ctx, macro_find(ctx, arg_line) ? COND_ACTIVE : COND_SKIPPING);
                    } else if (strcmp(directive, "ifndef") == 0) {
                        trim_trailing(arg_line);
                        cond_push(ctx, macro_find(ctx, arg_line) ? COND_SKIPPING : COND_ACTIVE);
                    } else if (strcmp(directive, "else") == 0) {
                        if (ctx->cond.depth == 0) {
                            snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                     "多余的 #else (行 %d)", ctx->line_num);
                            ctx->has_error = true;
                            return;
                        }
                        if (ctx->cond.stack[ctx->cond.depth - 1] == COND_ACTIVE)
                            ctx->cond.stack[ctx->cond.depth - 1] = COND_DONE;
                        else if (ctx->cond.stack[ctx->cond.depth - 1] == COND_SKIPPING)
                            ctx->cond.stack[ctx->cond.depth - 1] = COND_ACTIVE;
                        // COND_DONE 保持不变（禁止双重 #else）
                    } else if (strcmp(directive, "endif") == 0) {
                        cond_pop(ctx);
                        if (ctx->has_error) return;
                    } else if (strcmp(directive, "error") == 0) {
                        // #error "message"
                        char errmsg[512];
                        extract_include_path(line, errmsg, sizeof(errmsg));
                        if (errmsg[0] == '\0') {
                            // 尝试不带引号
                            const char *rest = line + 6;
                            while (*rest && isspace((unsigned char)*rest)) rest++;
                            strncpy(errmsg, rest, sizeof(errmsg) - 1);
                            errmsg[sizeof(errmsg) - 1] = '\0';
                        }
                        trim_trailing(errmsg);
                        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                 "#error: %s (行 %d)", errmsg, ctx->line_num);
                        ctx->has_error = true;
                        return;
                    } else {
                        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                 "未知预处理指令 '#%s' (行 %d)", directive, ctx->line_num);
                        ctx->has_error = true;
                        return;
                    }
                } else if (strcmp(line, "#else") == 0) {
                    // 纯 #else 无参数
                    if (ctx->cond.depth == 0) {
                        snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                 "多余的 #else (行 %d)", ctx->line_num);
                        ctx->has_error = true;
                        return;
                    }
                    if (ctx->cond.stack[ctx->cond.depth - 1] == COND_ACTIVE)
                        ctx->cond.stack[ctx->cond.depth - 1] = COND_DONE;
                    else if (ctx->cond.stack[ctx->cond.depth - 1] == COND_SKIPPING)
                        ctx->cond.stack[ctx->cond.depth - 1] = COND_ACTIVE;
                } else if (strcmp(line, "#endif") == 0) {
                    cond_pop(ctx);
                    if (ctx->has_error) return;
                } else {
                    snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                             "无效的预处理指令 (行 %d)", ctx->line_num);
                    ctx->has_error = true;
                    return;
                }
            } else {
                // 普通行
                if (is_active(ctx)) {
                    substitute_line(ctx, line);
                }
            }

            if (ctx->has_error) return;
        } else if (li < PP_MAX_LINE - 1) {
            line[li++] = *p;
        } else {
            // 行过长，截断
        }
    }

    // 处理最后一行（无换行符结尾）
    if (li > 0) {
        line[li] = '\0';
        ctx->line_num++;
        trim_leading(line);
        if (line[0] == '#') {
            if (is_active(ctx)) {
                char directive[32];
                char arg_line[PP_MAX_LINE] = "";
                sscanf(line, "#%31s %[^\n]", directive, arg_line);
                if (strcmp(directive, "endif") == 0) {
                    cond_pop(ctx);
                }
            }
        } else if (is_active(ctx)) {
            substitute_line(ctx, line);
        }
    }

    ctx->line_num = saved_line;
    free(clean);
}

// ========== 公共 API ==========

void preprocessor_run(const char *filepath, const char *src, PreprocessorResult *result) {
    PpMacroTable macrotab = {0};
    PpContext ctx;
    ctx.macros = &macrotab;
    ctx.cond.depth = 0;
    ctx.include_depth = 0;
    ctx.has_error = false;
    ctx.error_msg[0] = '\0';
    ctx.line_num = 0;
    ctx.output_cap = 4096;
    ctx.output = malloc(ctx.output_cap);
    ctx.output_len = 0;

    get_dir(filepath, ctx.dir, sizeof(ctx.dir));

    pp_process_source(&ctx, src, filepath);

    // 检查条件栈是否闭合
    if (!ctx.has_error && ctx.cond.depth > 0) {
        snprintf(ctx.error_msg, sizeof(ctx.error_msg),
                 "条件块未闭合（缺少 #endif）");
        ctx.has_error = true;
    }

    // 终止输出
    out_putc(&ctx, '\0');
    ctx.output_len--; // 不计入 null 终止符

    result->output = ctx.has_error ? NULL : ctx.output;
    result->has_error = ctx.has_error;
    strncpy(result->error_msg, ctx.error_msg, sizeof(result->error_msg) - 1);
    result->error_msg[sizeof(result->error_msg) - 1] = '\0';

    if (ctx.has_error) {
        free(ctx.output);
        result->output = NULL;
    }
}
