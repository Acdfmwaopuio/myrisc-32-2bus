#ifndef ABI_REGS_H
#define ABI_REGS_H

#include <string.h>

// MyRISC-32 ABI 寄存器名 → 编号查表
// 单源维护：PP 伪指令展开和 parser 的 parse_reg() 共用
static inline int abi_reg_lookup(const char *name) {
    static const struct { const char *name; int num; } tbl[] = {
        {"zero", 0}, {"ra",   1}, {"sp",   2}, {"gp",   3},
        {"tp",   4}, {"t3",   4},
        {"a0",   5}, {"a1",   6}, {"a2",   7}, {"a3",   8},
        {"s0",   9}, {"s1",  10}, {"s2",  11}, {"s3",  12},
        {"t0",  13}, {"t1",  14}, {"t2",  15},
    };
    for (size_t i = 0; i < sizeof(tbl) / sizeof(tbl[0]); i++) {
        if (strcmp(name, tbl[i].name) == 0)
            return tbl[i].num;
    }
    return -1;
}
#endif
