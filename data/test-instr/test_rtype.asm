// ============================================================
// 测试新增 R-type 微码：cmp, and, or, xor, not
// 结果存入内存地址 0x0100+，可用波形查看
// ============================================================

.org 0x00

    // ------ 准备测试数据 ------
    addi t0, zero, 0x0F        // t0 = 0x0F
    addi t1, zero, 0xF0        // t1 = 0xF0
    addi t2, zero, 0xFF        // t2 = 0xFF
    addi t3, zero, 0x00        // t3 = 0x00
    
    addi s0, zero, -1          // s0 = 0xFFFFFFFF
    addi s1, zero, -128        // s1 = 0xFFFFFF80
    
    addi s2, zero, 0x100       // s2 = 基址(用于 sw 存结果)

    // ------ and rd, rs1, rs2 ------
    and  a0, t2, t0            // a0 = 0xFF & 0x0F = 0x0F
    sw   a0, s2, 0x00          // 存 [0x100] = 0x0F

    and  a0, t2, t1            // a0 = 0xFF & 0xF0 = 0xF0
    sw   a0, s2, 0x04          // 存 [0x104] = 0xF0

    and  a0, t2, t3            // a0 = 0xFF & 0x00 = 0x00
    sw   a0, s2, 0x08          // 存 [0x108] = 0x00

    and  a0, s0, t2            // a0 = 0xFFFFFFFF & 0xFF = 0xFF
    sw   a0, s2, 0x0C          // 存 [0x10C] = 0xFF

    // ------ or rd, rs1, rs2 ------
    or   a0, t0, t1            // a0 = 0x0F | 0xF0 = 0xFF
    sw   a0, s2, 0x10          // 存 [0x110] = 0xFF

    or   a0, t0, t3            // a0 = 0x0F | 0x00 = 0x0F
    sw   a0, s2, 0x14          // 存 [0x114] = 0x0F

    or   a0, t3, t3            // a0 = 0x00 | 0x00 = 0x00
    sw   a0, s2, 0x18          // 存 [0x118] = 0x00

    // ------ xor rd, rs1, rs2 ------
    xor  a0, t2, t0            // a0 = 0xFF ^ 0x0F = 0xF0
    sw   a0, s2, 0x1C          // 存 [0x11C] = 0xF0

    xor  a0, t2, t2            // a0 = 0xFF ^ 0xFF = 0x00
    sw   a0, s2, 0x20          // 存 [0x120] = 0x00

    xor  a0, s0, s1            // a0 = 0xFFFFFFFF ^ 0xFFFFFF80 = 0x7F
    sw   a0, s2, 0x24          // 存 [0x124] = 0x7F

    // ------ not rd, rs1 ------
    not  a0, t2                // a0 = ~0xFF = 0xFFFFFF00
    sw   a0, s2, 0x28          // 存 [0x128] = 0xFFFFFF00

    not  a0, t3                // a0 = ~0x00 = 0xFFFFFFFF
    sw   a0, s2, 0x2C          // 存 [0x12C] = 0xFFFFFFFF

    not  a0, s0                // a0 = ~0xFFFFFFFF = 0x00000000
    sw   a0, s2, 0x30          // 存 [0x130] = 0x00000000

    // ------ cmp rd, rs1, rs2 (有符号) ------
    // 正 < 正
    cmp  a0, t0, t1            // a0 = (0x0F < 0xF0) ? 1 : 0 → 1
    sw   a0, s2, 0x34          // 存 [0x134] = 1

    // 正 > 正
    cmp  a0, t1, t0            // a0 = (0xF0 < 0x0F) ? 1 : 0 → 0
    sw   a0, s2, 0x38          // 存 [0x138] = 0

    // 正 = 正
    cmp  a0, t0, t0            // a0 = (0x0F < 0x0F) ? 1 : 0 → 0
    sw   a0, s2, 0x3C          // 存 [0x13C] = 0

    // 负 < 正
    cmp  a0, s0, t0            // a0 = (-1 < 0x0F) ? 1 : 0 → 1
    sw   a0, s2, 0x40          // 存 [0x140] = 1

    // 负 < 负
    cmp  a0, s1, s0            // a0 = (-128 < -1) ? 1 : 0 → 1
    sw   a0, s2, 0x44          // 存 [0x144] = 1

    // 负 = 负
    cmp  a0, s0, s0            // a0 = (-1 < -1) ? 1 : 0 → 0
    sw   a0, s2, 0x48          // 存 [0x148] = 0

    // ------ 结束：无限循环 ------
halt:
    beq  zero, zero, @halt
