
.org 0x00000000
start:
    addi  r1, r0, 20         // r1 = 20
    addi  r2, r0, 6          // r2 = 6

    muliu r3, r1, 6          // [0] r3 = 20 * 6 = 120
    diviu r4, r1, 6          // [1] r4 = 20 / 6 = 3
    remiu r5, r1, 6          // [2] r5 = 20 % 6 = 2

    mulu  r6, r1, r2         // [3] r6 = 20 * 6 = 120
    divu  r7, r1, r2         // [4] r7 = 20 / 6 = 3
    remu  r8, r1, r2         // [5] r8 = 20 % 6 = 2

halt:
    beq   r0, r0, @halt      // 兜底自旋
