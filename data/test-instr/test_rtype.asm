// ============================================================
// 测试新增 R-type 微码
//   and/or/xor/not: 仅测一次
//   cmp (有符号): 全部比较条件
//   cmpu(无符号): 全部比较条件
// 结果可见于寄存器 a0，波形中查看
// ============================================================

.org 0x00

    // ====== 准备测试数据 ======
    addi t0, zero, 0x0F        // t0 = 15（正数）
    addi t1, zero, 0xF0        // t1 = 240（正数，有符号视为 -16）
    addi t2, zero, 0xFF        // t2 = 255
    addi t3, zero, 0x00        // t3 = 0
    addi s0, zero, -1          // s0 = 0xFFFFFFFF（有符号 -1）
    addi s1, zero, -128        // s1 = 0xFFFFFF80（有符号 -128）

    // ====== and ======
    and  a0, t2, t0            // a0 = 0xFF & 0x0F = 0x0F
    addi zero, a0, 0

    // ====== or ======
    or   a0, t0, t1            // a0 = 0x0F | 0xF0 = 0xFF
    addi zero, a0, 0

    // ====== xor ======
    xor  a0, t2, t0            // a0 = 0xFF ^ 0x0F = 0xF0
    addi zero, a0, 0

    // ====== not ======
    not  a0, t2                // a0 = ~0xFF = 0xFFFFFF00
    addi zero, a0, 0

    // ====== cmp (有符号) ======
    // 正数 < 正数:  15 < 240 → -1
    cmp  a0, t0, t1
    addi zero, a0, 0

    // 正数 > 正数:  240 < 15 → 0xFFFFFFFF（有符号：-16 < 15 → -1）
    cmp  a0, t1, t0
    addi zero, a0, 0

    // 正数 = 正数:  15 < 15 → 0
    cmp  a0, t0, t0
    addi zero, a0, 0

    // 负数 < 正数:  -1 < 15 → 0xFFFFFFFF
    cmp  a0, s0, t0
    addi zero, a0, 0

    // 正数 < 负数:  15 < -1 → 0（反直觉？有符号: 15 > -1 → 0）
    cmp  a0, t0, s0
    addi zero, a0, 0

    // 负数 < 负数:  -128 < -1 → 0xFFFFFFFF
    cmp  a0, s1, s0
    addi zero, a0, 0

    // 负数 > 负数:  -1 < -128 → 0
    cmp  a0, s0, s1
    addi zero, a0, 0

    // 负数 = 负数:  -1 < -1 → 0
    cmp  a0, s0, s0
    addi zero, a0, 0

    // ====== cmpu (无符号) ======
    // 正数 < 正数:  15 < 240 → 0xFFFFFFFF
    cmpu a0, t0, t1
    addi zero, a0, 0

    // 正数 > 正数:  240 < 15 → 0
    cmpu a0, t1, t0
    addi zero, a0, 0

    // 正数 = 正数:  15 < 15 → 0
    cmpu a0, t0, t0
    addi zero, a0, 0

    // 正数 < 大数:  255 < 0xFFFFFFFF → 0xFFFFFFFF
    cmpu a0, t2, s0
    addi zero, a0, 0

    // 大数 < 正数:  0xFFFFFFFF < 255 → 0
    cmpu a0, s0, t2
    addi zero, a0, 0

    // 极大数 < 极小数:  0xFFFFFF80 < 0xFFFFFFFF → 0xFFFFFFFF
    cmpu a0, s1, s0
    addi zero, a0, 0

    // 相等:  0xFFFFFFFF < 0xFFFFFFFF → 0
    cmpu a0, s0, s0
    addi zero, a0, 0

    // 零 < 正数:  0 < 15 → 0xFFFFFFFF
    cmpu a0, t3, t0
    addi zero, a0, 0

    // 零 < 负数(无符号视为大数): 0 < 0xFFFFFFFF → 0xFFFFFFFF
    cmpu a0, t3, s0
    addi zero, a0, 0

    // ====== 结束 ======
halt:
    beq  zero, zero, @halt
