#ifndef ABI_REGS_H
#define ABI_REGS_H

#include <string.h>

// MyRISC-32 ABI 寄存器名 → 编号查表
// 单源维护：PP 伪指令展开和 parser 的 parse_reg() 共用
static inline int abi_reg_lookup(const char *name) {
    static const struct { const char *name; int num; } tbl[] = {
        {"zero", 0},
        {"ra",   1},
        {"sp",   2},
        {"gp",   3},
        {"a0",   4}, {"a1",   5}, {"a2",   6}, {"a3",   7},
        {"t0",   8}, {"t1",   9}, {"t2",  10}, {"t3",  11},
        {"s0",  12}, {"s1",  13}, {"s2",  14},
        {"tp",  15},
    };
    for (size_t i = 0; i < sizeof(tbl) / sizeof(tbl[0]); i++) {
        if (strcmp(name, tbl[i].name) == 0)
            return tbl[i].num;
    }
    return -1;
}
#endif
