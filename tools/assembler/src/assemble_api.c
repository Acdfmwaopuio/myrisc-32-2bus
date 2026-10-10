#include "assemble_api.h"
#include "instruct_def.h"
#include "abi_regs.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <ctype.h>

/* ── Encoding macros ── */
#define ENC_I(op, rd, rs1, imm)  ((uint32_t)(op) | ((uint32_t)(rd) << 8)  | \
                                  ((uint32_t)(rs1) << 12) | ((uint16_t)(imm) << 16))
#define ENC_R(op, rd, rs1, rs2)  ((uint32_t)(op) | ((uint32_t)(rd) << 8)  | \
                                  ((uint32_t)(rs1) << 12) | ((uint32_t)(rs2) << 16))
#define ENC_SW(op, rs1, rs2, im) ((uint32_t)(op) | (((uint32_t)(im) >> 12) & 0xF) << 8 | \
                                  ((uint32_t)(rs1) << 12) | ((uint32_t)(rs2) << 16) | \
                                  ((uint32_t)(im) & 0xFFF) << 20)
#define ENC_CSR(op, rd, rs1, rs2, off) \
                                 ((uint32_t)(op) | ((uint32_t)(rd)  << 8)  | \
                                  ((uint32_t)(rs1) << 12) | ((uint32_t)(rs2) << 16) | \
                                  (((uint32_t)(off) & 0xFFF) << 20))
#define ENC_LUI(op, rd, imm20)   ((uint32_t)(op) | ((uint32_t)(rd) << 8) | \
                                  (((uint32_t)(imm20) & 0xFFFFF) << 12))

/* ── Register lookup: rN or ABI alias ── */
static int lookup_reg(const char *s) {
    if (s[0] == 'r' && s[1] >= '0' && s[1] <= '9') {
        int n = atoi(s + 1);
        if (n >= 0 && n <= 15) return n;
    }
    return abi_reg_lookup(s);
}

/* ── Immediate parse ── */
static int parse_imm(const char *s, bool *ok) {
    char *end;
    long v = strtol(s, &end, 0);
    if (ok) *ok = (*end == '\0');
    return (int)v;
}

/* ── Split comma-separated operands into buf, return field pointers ── */
/* copies src into buf, replaces commas with NULs, sets f[0..n-1] */
static int split_ops(/*out*/ char *buf, int bufsz,
                     const char *src, /*out*/ const char **f, int maxf)
{
    if (!src || !*src) return 0;
    strncpy(buf, src, bufsz - 1);
    buf[bufsz - 1] = '\0';

    int n = 0;
    char *p = buf;
    while (*p && n < maxf) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;
        f[n++] = p;
        while (*p && *p != ',') p++;
        if (*p == ',') {
            *p++ = '\0';
            while (*p == ' ') p++;
        }
    }
    return n;
}

/* ── Main API ── */
bool asm_encode(const char *mnemonic, const char *operands, uint32_t *out)
{
    if (!mnemonic || !*mnemonic) return false;

    uint8_t op = mnemonic_to_opcode(mnemonic);
    if (!opcode_is_valid(op)) {
        fprintf(stderr, "asm_encode: unknown mnemonic '%s'\n", mnemonic);
        return false;
    }

    InsnFormat fmt = opcode_to_format(op);
    int num = opcode_to_num_operands(op);

    /* Parse operands */
    char buf[256];
    const char *f[4] = {0};
    int got = split_ops(buf, sizeof(buf), operands, f, 4);

    if (got != num) {
        fprintf(stderr, "asm_encode: '%s' expects %d operands, got %d\n",
                mnemonic, num, got);
        return false;
    }

    int r[4], im;
    bool ok;

    switch (fmt) {
    case FMT_NONE:            /* nop, iret */
        if (op == OPCODE_NOP) {
            /* nop is a pseudo-instruction: addi r0,r0,0 = 0x00000001 */
            *out = 0x00000001;
        } else {
            *out = op;
        }
        return true;

    case FMT_R: {             /* rd, rs1[, rs2] */
        for (int i = 0; i < 3 && i < num; i++)
            if ((r[i] = lookup_reg(f[i])) < 0) goto bad_reg;
        *out = (num == 3) ? ENC_R(op, r[0], r[1], r[2])
                          : ENC_R(op, r[0], r[1], 0);  /* 2 操作数 R 型，rs2=0（not 已改为预处理器伪指令） */
        return true;
    }

    case FMT_I:               /* rd, rs1, imm  OR  rd, imm20 (LUI) */
        if (num == 2) {
            /* LUI: rd, imm20 */
            if ((r[0] = lookup_reg(f[0])) < 0) goto bad_reg;
            im = parse_imm(f[1], &ok);
            if (!ok) { fprintf(stderr, "bad immediate '%s'\n", f[1]); return false; }
            *out = ENC_LUI(op, r[0], im);
        } else {
            /* normal I-type: rd, rs1, imm */
            if ((r[0] = lookup_reg(f[0])) < 0) goto bad_reg;
            if ((r[1] = lookup_reg(f[1])) < 0) goto bad_reg;
            im = parse_imm(f[2], &ok);
            if (!ok) { fprintf(stderr, "bad immediate '%s'\n", f[2]); return false; }
            *out = ENC_I(op, r[0], r[1], (int16_t)im);
        }
        return true;

    case FMT_CSR:             /* csrr: rd, rs2, off  |  csrrw: rd, rs1, rs2, off */
        /* CSR 号不是立即数，是 R[rs2] + sext12(off) 算出来的 —— 所以这里
           把三个寄存器字段都照原样编进去，由 CPU 去算。 */
        if (num == 4) {
            for (int i = 0; i < 3; i++)
                if ((r[i] = lookup_reg(f[i])) < 0) goto bad_reg;   /* rd, rs1, rs2 */
            im = parse_imm(f[3], &ok);
            if (!ok) { fprintf(stderr, "bad immediate '%s'\n", f[3]); return false; }
            *out = ENC_CSR(op, r[0], r[1], r[2], im);
        } else {
            if ((r[0] = lookup_reg(f[0])) < 0) goto bad_reg;       /* rd */
            if ((r[1] = lookup_reg(f[1])) < 0) goto bad_reg;       /* rs2 */
            im = parse_imm(f[2], &ok);
            if (!ok) { fprintf(stderr, "bad immediate '%s'\n", f[2]); return false; }
            *out = ENC_CSR(op, r[0], 0, r[1], im);
        }
        return true;

    case FMT_SW:              /* rs1, rs2, imm */
        if ((r[0] = lookup_reg(f[0])) < 0) goto bad_reg;
        if ((r[1] = lookup_reg(f[1])) < 0) goto bad_reg;
        im = parse_imm(f[2], &ok);
        if (!ok) { fprintf(stderr, "bad immediate '%s'\n", f[2]); return false; }
        *out = ENC_SW(op, r[0], r[1], im);
        return true;

    default:
        fprintf(stderr, "asm_encode: unhandled format for '%s'\n", mnemonic);
        return false;
    }

bad_reg:
    fprintf(stderr, "asm_encode: bad register '%s'\n", (f && f[0]) ? f[0] : "<?>");
    return false;
}
