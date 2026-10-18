#include "preprocessor.h"
#include "abi_regs.h"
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

// ========== 伪指令展开 ==========

typedef struct {
    const char *name;
    // 模板: $r=寄存器(查ABI), $l=标签(原样), $i=立即数(原样), \n=换行。
    // 占位符默认**按出现顺序**取操作数；同一个操作数要在一个模板里用两次时，
    // 可以在字母后写序号：$r0=第 0 个操作数，$l1=第 1 个操作数（见 la）。
    const char *tmpl;
} PseudoEntry;

static const PseudoEntry pseudo_table[] = {
    {"mv",    "addi $r, $r, 0"},
    {"li",    "addi $r, r0, $i"},
    // la rd, label —— 把 label 的地址装进 rd，**PC 相对（PIC）**。
    //
    // 展开成 auipc + addi 一对（与手写完全一致）：
    //     auipc rd, @label      # REL_PCREL_HI20：高 20 位（相对本条指令）
    //     addi  rd, rd, @label  # REL_PCREL_LO12：低 12 位（相对上一条 auipc）
    //     rd = label（任意地址，且代码本身位置无关）
    //
    // ⚠ 这是**位置无关**的取址方式，符号地址（全局量、函数指针）走这条；
    //   `@label` 在本汇编器里就是"PC 相对"的记号。两条必须相邻 —— 模板保证
    //   了这一点（手写这对时链接器会硬校验，见 ldcore.c 的 REL_PCREL_LO12）。
    //
    // ⚠ 要**绝对地址**（位置相关，只该用在写死的绝对地址上，比如必须固定
    //   在某个物理地址的东西）用 lla，不要用 la。
    //
    // 模板里 rd/label 各用两次，所以用带序号的 $r0 / $l1。
    {"la",    "auipc $r0, @$l1\naddi $r0, $r0, @$l1"},
    // lla rd, label —— 把 label 的**32 位绝对地址**装进 rd（位置相关）。
    //
    // 展开成 lui + addi 一对：
    //     lui  rd, label        # REL_HI20：高 20 位，链接期补 +0x800 后 >>12
    //     addi rd, rd, label    # REL_LO12：低 12 位，有符号
    //     rd = label（链接期焊死在链接基址上）
    //
    // ⚠ 只该用在"本来就是固定绝对地址"的场合（例如必须按物理地址访问的
    //   东西、或刻意把地址钉死在链接基址）。镜像换个加载地址后，这里的
    //   地址不会跟着变 —— 本项目的北桥对未译码地址"静默成功"，症状是数据
    //   悄悄不对而不是崩，所以符号地址请用 la（PIC）。
    //
    // ⚠ 标签**不写 @**：@ 是 PC 相对记号，lla 要的是绝对地址。写
    //   `lla rd, @sym` 会被展开成 `lui rd, @sym`，由 lui 的解析直接报错。
    {"lla",   "lui $r0, $l1\naddi $r0, $r0, $l1"},
    {"ret",   "jalr r0, r1, 0"},
    {"jr",    "jalr r0, $r, 0"},
    // ⚠ `call` 必须展开成 **PC 相对** 的 `jal`，不能是 `jalr ra, r0, @target`。
    //   起因：`@label` 的重定位是 REL_PCREL16（值 = S − P，见 ldcore.c
    //   apply_relocations），而 `jalr rd, rs1, imm` 的语义是 `PC = rs1 + imm`
    //   —— 基址是**寄存器**，不是 PC。两者拼在一起就退化成
    //       PC = r0 + (target − 本条地址) = target − 本条地址
    //   于是只要调用点不在地址 0 就必然跳错。实测：`call` 在 0x44、子程序在
    //   0x80 时编码成 `jalr r1, r0, 60`，PC 跳到 0x3C；而子程序在 0x80 前一条
    //   恰好是空指令时，它会"顺着掉进"子程序，看起来像是对的 —— 这种错最难查。
    //   `jal` 才是 `PC = PC + imm`，@label 本来就是为它和陈旧的分支指令准备的。
    //   （想要 32 位任意地址可达的调用得上 lui+addi+jalr 三条并占用一个临时
    //     寄存器；jal 的 ±32K 由链接器硬报错兜底，不会静默跑飞，够用。）
    //   注：C 工具链（QBE 的 myrisc32 后端 emit.c）一直发的就是 `jal ra, r0, @sym`。
    {"call",  "jal r1, r0, @$l"},
    // `j` = 无条件跳转，不写链接寄存器。**rd 和 rs1 都必须钉死成 r0**，
    //   理由和上面 `call` 那条是同一个，而且这里更容易踩：
    //   本机的 `jal` 语义是 `PC = past_pc + simm32 + R[rs1]`（见
    //   tools/mcode_processor/mcode_srcs/2F-jal 的三拍），所以
    //       jal rd, r0, @label   -> 纯 PC 相对        ✅
    //       jal rd, rX, @label   -> PC 相对 + 寄存器偏移 ⚠ 和 `jalr` 同类陷阱
    //   模板里 rs1 写死 r0 之后：占位符只剩一个 `$l`，`j t0, label` 会被
    //   pseudo_tmpl_ops 直接挡掉，那个形态就**写不出来**。
    //   另外它完全无副作用：rd=r0 的写在 regf 里被丢掉（we_int 判 wa != 0），
    //   rs1=r0 读出来恒 0 —— 比 `call` 干净（`call` 必然踩掉 ra）。
    {"j",     "jal r0, r0, @$l"},
    {"beqz",  "beq $r, r0, @$l"},
    {"bnez",  "bneq $r, r0, @$l"},
    {"push",  "addi r2, r2, -4\nsw $r, r2, 0"},
    {"pop",   "lw $r, r2, 0\naddi r2, r2, 4"},
    {"not",   "nor $r, $r, r0"},

    // ---- CSR 家族的可读别名 ----
    //   纯文本展开：不占 opcode、不占微码、不动 rtl。CTX = CSR 0，
    //   语义见 rtl-design/cpu_2bus_ver.v 的「CSR 文件」与 doc/OPCODES.md。
    //
    //   ⚠ 旧版 `swctx rs1, simm`（`ctx = R[rs1] + simm`）的**偏移形式没了**：
    //     `csrrw` 的 12 位立即数槽被 CSR **号**占了，写值那一侧没有 `+simm`
    //     寻址。而"先 addi 再 swctx"需要一个临时寄存器 —— 伪指令悄悄改掉一个
    //     通用寄存器是不可接受的，所以宁可不提供、让汇编器直接报错，也不要
    //     一个会静默破坏调用者寄存器的别名。
    //     真需要偏移就手写：`addi rT, rX, k` 然后 `swctx rT`。
    {"swctx",  "csrrw r0, $r, r0, 0"},   // ctx ← R[rX]（旧号丢弃）
    {"xchctx", "csrrw $r, $r, r0, 0"},   // 旧 ctx → rX，ctx ← R[rX]；写同名 = 原子交换
    {"rdctx",  "csrr $r, r0, 0"},        // rX ← ctx
};

// 模板要几个操作数 = 模板里用到的**最大操作数序号 + 1**。
//   用来在展开**之前**挡住"多给了操作数"：模板引擎是"每遇到一个占位符就取
//   下一个操作数"，多出来的**默默丢掉** —— 于是 `mv r1, r2, r3` 会变成
//   `addi r1, r2, 0`、`swctx r1, 5` 会变成"切到 R[1]"并丢掉 5。
//   这类"少干了一件事却看不出来"的错最难查，所以在这里硬报。
//
// 占位符两种写法：
//   $r/$i/$l        -> 按出现顺序取：第 1 个占位符取第 0 个操作数，依此类推
//   $r0/$l1/...     -> 显式取第 N 个操作数（同一个操作数可以重复用）
// 两种可以混用；显式序号的占位符**不**推进顺序计数器。
static int pseudo_tmpl_ops(const char *tmpl) {
    int seq = 0, max_idx = -1;
    for (const char *p = tmpl; *p; p++)
        if (*p == '$' && (p[1] == 'r' || p[1] == 'i' || p[1] == 'l')) {
            int idx;
            if (p[2] >= '0' && p[2] <= '9') {
                idx = p[2] - '0';
                p += 2;
            } else {
                idx = seq++;
                p += 1;
            }
            if (idx > max_idx) max_idx = idx;
        }
    return max_idx + 1;
}

#define PSEUDO_COUNT (sizeof(pseudo_table) / sizeof(pseudo_table[0]))

// 从行中提取第一个单词（伪指令名）
static void first_word(const char *line, char *word, size_t word_size) {
    while (*line && isspace((unsigned char)*line)) line++;
    size_t i = 0;
    while (line[i] && !isspace((unsigned char)line[i]) && i < word_size - 1) {
        word[i] = line[i];
        i++;
    }
    word[i] = '\0';
}

// 从行中截取伪指令名之后的操作数字符串
static const char *arg_str(const char *line) {
    while (*line && isspace((unsigned char)*line)) line++;
    while (*line && !isspace((unsigned char)*line)) line++;
    while (*line && isspace((unsigned char)*line)) line++;
    return line;
}

// 提取第 n 个操作数（逗号分隔），返回临时字符串
static bool operand_at(const char *args, int idx, char *out, size_t out_size) {
    const char *p = args;
    int cur = 0;
    while (*p) {
        // 跳过前导空格
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;
        const char *start = p;
        // 读到逗号或末尾
        while (*p && *p != ',') p++;
        if (cur == idx) {
            size_t len = p - start;
            // 去尾空格
            while (len > 0 && isspace((unsigned char)start[len - 1])) len--;
            if (len >= out_size) len = out_size - 1;
            strncpy(out, start, len);
            out[len] = '\0';
            return true;
        }
        cur++;
        if (*p) p++; // 跳过逗号
    }
    return false;
}

// 展开一条伪指令，返回 true 表示已处理
static bool pseudo_expand(PpContext *ctx, const char *line) {
    char pname[32];
    first_word(line, pname, sizeof(pname));
    
    for (size_t i = 0; i < PSEUDO_COUNT; i++) {
        if (strcmp(pname, pseudo_table[i].name) != 0) continue;
        
        const char *args = arg_str(line);
        const char *tmpl = pseudo_table[i].tmpl;
        int op_idx = 0;

        // 多给的操作数必须报错，不能默默丢掉（理由见 pseudo_tmpl_ops）
        {
            char extra[PP_MAX_NAME];
            int want = pseudo_tmpl_ops(tmpl);
            if (operand_at(args, want, extra, sizeof(extra))) {
                snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                         "伪指令 '%s' 只接受 %d 个操作数，多给了 '%s'",
                         pname, want, extra);
                ctx->has_error = true;
                return true;
            }
        }
        char result[PP_MAX_LINE * 2];
        size_t ri = 0;
        
        while (*tmpl && ri < sizeof(result) - 1) {
            if (*tmpl == '$') {
                tmpl++;
                char kind = *tmpl;
                if (!kind) break;            // 行尾孤立的 '$'：忽略
                int fixed = -1;              // -1 = 按出现顺序取
                if ((kind == 'r' || kind == 'i' || kind == 'l') &&
                    tmpl[1] >= '0' && tmpl[1] <= '9') {
                    fixed = tmpl[1] - '0';   // $r0 / $l1：显式操作数序号
                    tmpl += 2;
                } else {
                    tmpl += 1;
                }
                int aidx = (fixed >= 0) ? fixed : op_idx++;
                char op[PP_MAX_NAME];
                switch (kind) {
                    case 'r': { // 寄存器 → 查 ABI 表，输出 rN
                        if (!operand_at(args, aidx, op, sizeof(op))) {
                            snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                     "伪指令 '%s' 缺少操作数", pname);
                            ctx->has_error = true;
                            return true;
                        }
                        int reg = abi_reg_lookup(op);
                        if (reg < 0) {
                            // 也可能是 rN 格式
                            if (op[0] == 'r') {
                                char *ep; long v = strtol(op + 1, &ep, 10);
                                if (*ep == '\0' && v >= 0 && v <= 15) {
                                    reg = (int)v;
                                }
                            }
                        }
                        if (reg < 0) {
                            snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                     "伪指令 '%s': 无效寄存器 '%s'", pname, op);
                            ctx->has_error = true;
                            return true;
                        }
                        int n = snprintf(result + ri, sizeof(result) - ri, "r%d", reg);
                        if (n > 0) ri += n;
                        break;
                    }
                    case 'l': // 标签 → 原样输出
                    case 'i': // 立即数 → 原样输出
                        if (!operand_at(args, aidx, op, sizeof(op))) {
                            snprintf(ctx->error_msg, sizeof(ctx->error_msg),
                                     "伪指令 '%s' 缺少操作数", pname);
                            ctx->has_error = true;
                            return true;
                        }
                        size_t olen = strlen(op);
                        if (ri + olen < sizeof(result)) {
                            memcpy(result + ri, op, olen);
                            ri += olen;
                        }
                        break;
                    default:
                        // 不是已知占位符：把 '$' 后面的字符原样输出（保持旧行为）
                        if (ri < sizeof(result) - 1) result[ri++] = kind;
                        break;
                }
            } else if (*tmpl == '\\' && *(tmpl + 1) == 'n') {
                // 换行
                result[ri] = '\0';
                out_line(ctx, result);
                ri = 0;
                tmpl += 2;
                // 跳过模板中换行后的前导空格
                while (*tmpl == ' ') tmpl++;
            } else {
                result[ri++] = *tmpl++;
            }
        }
        result[ri] = '\0';
        out_line(ctx, result);
        return true;
    }
    return false; // 不是伪指令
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
                // 普通行：先试伪指令展开，再退到宏替换
                if (is_active(ctx)) {
                    if (!pseudo_expand(ctx, line)) {
                        substitute_line(ctx, line);
                    }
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
            if (!pseudo_expand(ctx, line)) {
                substitute_line(ctx, line);
            }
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
