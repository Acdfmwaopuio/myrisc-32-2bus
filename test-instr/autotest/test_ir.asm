
.org 0x00000000
start:
    addi  r1, r0, 10         // r1 = 10
    addi  r2, r0, 3          // r2 = 3

// ── Phase A：12 条 -> r3..r14 ──────────────────────────────────────────
    shli  r3,  r1, 2         // [0]  10 << 2      = 40
    srai  r4,  r1, 2         // [1]  10 >>> 2     = 2  (算术右移)
    subi  r5,  r1, 4         // [2]  10 - 4       = 6
    muliu r6,  r1, 3         // [3]  10 * 3       = 30
    diviu r7,  r1, 3         // [4]  10 / 3       = 3
    remiu r8,  r1, 3         // [5]  10 % 3       = 1
    add   r9,  r1, r2        // [6]  10 + 3       = 13
    cmp   r10, r1, r2        // [7]  10 > 3 有符号 = 1
    and   r11, r1, r2        // [8]  10 & 3       = 2
    or    r12, r1, r2        // [9]  10 | 3       = 11
    shl   r13, r1, r2        // [10] 10 << 3      = 80
    sra   r14, r1, r2        // [11] 10 >>> r2    = 1  (算术右移)

    addi  r15, r0, 0xAA      // marker A
    nop
    nop
    nop
    nop

// ── Phase B：7 条 -> r3..r9 ────────────────────────────────────────────
    sub   r3, r1, r2         // [12] 10 - 3       = 7
    xor   r4, r1, r2         // [13] 10 ^ 3       = 9
    cmpu  r5, r2, r1         // [14] 3 < 10 无符号 = 0xFFFFFFFF
    mulu  r6, r1, r2         // [15] 10 * 3       = 30
    divu  r7, r1, r2         // [16] 10 / 3       = 3
    remu  r8, r1, r2         // [17] 10 % 3       = 1
    not   r9, r1             // [18] ~10          = 0xFFFFFFF5

    addi  r15, r0, 0xBB      // marker B
    nop
    nop
    nop
    nop
    // 之后自然跑进全 0 区（等价 nop）；tb 在 marker B 后已收工
