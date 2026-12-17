
.org 0x00000000
start:
    lui   r3, 0x000F         // [lui] imm << 12
    lw    r4, 0x200(r0)      // [lw]  读预置字
    lbu    r5, 0x204(r0)      // [lbu]  读预置字节

    addi  r6, r0, 0x1234
    sw    r6, 0x300(r0)      // [sw]  写 4 字节

    addi  r7, r0, 0x00A5
    sb    r7, 0x304(r0)      // [sb]  写 1 字节

    addi  r15, r0, 0xAA      // marker
    nop
    nop
    nop
    nop
    // 之后自然跑进全 0 区（等价 nop）；tb 收到 marker 就收工

// ── 供 lw / lbu 读取的预置数据（放在程序之后，互不重叠）──
.org 0x200
.word 0x11223344
.org 0x204
.word 0x0000005A
