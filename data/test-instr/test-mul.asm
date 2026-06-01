// 乘除指令单次测试
// 初始值：r1 = 10, r2 = 3

.org 0x00
start:
    addi r1, r0, 0x000A          // r1 = 10
    addi r2, r0, 0x0003          // r2 = 3

    // ── I 型乘除 ──
    muliu r5, r1, 0x0003         // r5 = 10 * 3 = 30 (0x001E)
    diviu r6, r1, 0x0003         // r6 = 10 / 3 = 3  (0x0003)
    remiu r7, r1, 0x0003         // r7 = 10 % 3 = 1  (0x0001)

    // ── R 型乘除 ──
    mulu  r8, r1, r2             // r8 = 10 * 3 = 30 (0x001E)
    divu  r9, r1, r2             // r9 = 10 / 3 = 3  (0x0003)
    remu r10, r1, r2             // r10 = 10 % 3 = 1 (0x0001)

    // ── 循环结束 ──
.end 0x00
halt:
    beq r0, r0, @halt            // 自旋
