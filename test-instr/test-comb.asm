// 组合逻辑指令单次测试
// 覆盖已适配双总线的 15 条指令
// 初始值：
//   r1 = 0x000A (10)
//   r2 = 0x0003 (3)
//   r3 = 0xF000 (大正数，用于验证符号扩展)
//   r4 = 0x0000

.org 0x00
start:
    // ── 设置初始值 ──
    addi r1, r0, 0x000A        // r1 = 10
    addi r2, r0, 0x0003        // r2 = 3
    lui  r3, 0x000F            // r3 = 0x000F000
    addi r4, r0, 0x0000        // r4 = 0

    // ── R 型算术 ──
    add  r5, r1, r2            // r5 = 10 + 3 = 13
    sub  r6, r1, r2            // r6 = 10 - 3 = 7
    cmp  r7, r1, r2            // r7 = (10 > 3) → cmp 置 GT 标志
    cmpu r8, r1, r2            // r8 = unsigned(10) > unsigned(3)

    // ── R 型逻辑/移位 ──
    and  r9,  r1, r2           // r9 = 10 & 3 = 2
    or   r10, r1, r2           // r10 = 10 | 3 = 11
    xor  r11, r1, r2           // r11 = 10 ^ 3 = 9
    not  r12, r1               // r12 = ~10 = 0xFFFFFFF5

    shl  r13, r1, r2           // r13 = 10 << (3 & 0x1F) = 80
    rol  r14, r1, r2           // r14 = rotate_left(10, 3) = 80

    // ── I 型算术/移位 ──
    shli r15, r1, 0x0002       // r15 = 10 << 2 = 40
    roli r13, r1, 0x0002       // r16 = rotate_left(10, 2)
    subi r14, r1, 0x0005       // r17 = 10 - 5 = 5

    // ── 循环结束 ──
.end 0x00
halt:
    beq r0, r0, @halt          // 自旋
