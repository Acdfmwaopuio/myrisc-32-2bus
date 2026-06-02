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
    addi t2, zero, 0xFF        // t2 = 255（正数）
    addi t3, zero, 0x00        // t3 = 0
    addi s0, zero, -1          // s0 = 0xFFFFFFFF（有符号 -1）
    addi s1, zero, -128        // s1 = 0xFFFFFF80（有符号 -128）
    addi s2, zero, -16         // s2 = 0xFFFFFFF0（有符号 -16）

    // ====== and ======
    and  a0, t2, t0            // a0 = 0xFF & 0x0F = 0x0F
    addi zero, a0, 0

    // ====== or ======
    or   a0, t0, t2            // a0 = 0x0F | 0xFF = 0xFF
    addi zero, a0, 0

    // ====== xor ======
    xor  a0, t2, t0            // a0 = 0xFF ^ 0x0F = 0xF0
    addi zero, a0, 0

    // ====== not ======
    not  a0, t2                // a0 = ~0xFF = 0xFFFFFF00
    addi zero, a0, 0

    // ====== cmp (有符号比较) ======
    // Verilog: $signed(p1) < $signed(p2) → result = -1
    //          $signed(p1) > $signed(p2) → result =  1
    //          $signed(p1)==$signed(p2) → result =  0

    // 正 < 正:  15 < 255 → -1
    cmp  a0, t0, t2
    addi zero, a0, 0

    // 正 > 正:  255 < 15 → 0
    cmp  a0, t2, t0
    addi zero, a0, 0

    // 正 = 正:  15 < 15 → 0
    cmp  a0, t0, t0
    addi zero, a0, 0

    // 负 < 正:  -1 < 15 → -1
    cmp  a0, s0, t0
    addi zero, a0, 0

    // 正 < 负:  15 < -1 → 0  (15 > -1, 所以不小于)
    cmp  a0, t0, s0
    addi zero, a0, 0

    // 负 < 负:  -128 < -1 → -1
    cmp  a0, s1, s0
    addi zero, a0, 0

    // 负 > 负:  -1 < -128 → 0
    cmp  a0, s0, s1
    addi zero, a0, 0

    // 负 = 负:  -1 < -1 → 0
    cmp  a0, s0, s0
    addi zero, a0, 0

    // 负 < 负:  -16 < -1 → -1
    cmp  a0, s2, s0
    addi zero, a0, 0

    // ====== cmpu (无符号比较) ======
    // Verilog: p1 < p2 (unsigned) → result = -1
    //          p1 > p2 (unsigned) → result =  1
    //          p1 == p2 (unsigned) → result =  0

    // 正 < 正:  15 < 255 → -1
    cmpu a0, t0, t2
    addi zero, a0, 0

    // 正 > 正:  255 < 15 → 0
    cmpu a0, t2, t0
    addi zero, a0, 0

    // 正 = 正:  15 < 15 → 0
    cmpu a0, t0, t0
    addi zero, a0, 0

    // 小 < 大(负):  255 < 0xFFFFFFFF → -1
    cmpu a0, t2, s0
    addi zero, a0, 0

    // 大(负) < 小:  0xFFFFFFFF < 255 → 0
    cmpu a0, s0, t2
    addi zero, a0, 0

    // 极大 < 极大:  0xFFFFFF80 < 0xFFFFFFFF → -1
    cmpu a0, s1, s0
    addi zero, a0, 0

    // 相等:  0xFFFFFFFF < 0xFFFFFFFF → 0
    cmpu a0, s0, s0
    addi zero, a0, 0

    // 零 < 正:  0 < 15 → -1
    cmpu a0, t3, t0
    addi zero, a0, 0

    // 零 < 大(负):  0 < 0xFFFFFFFF → -1
    cmpu a0, t3, s0
    addi zero, a0, 0

    // ====== 结束 ======
halt:
    beq  zero, zero, @halt
