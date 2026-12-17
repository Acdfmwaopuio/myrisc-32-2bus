
.org 0x00000000
	.globl _start
_start:

    addi  r9, r0, -5120            // r9  = 0xFFFF_EC00 = TIMER_BASE
    addi  r8, r0, -1               // 0xFFFF_FFFF（`li` 只有 16 位有符号，只能这么造）
    sw    r8, 0x004(r9)            // LOAD
    sw    r8, 0x008(r9)            // COUNT
    addi  r8, r0, 1
    sw    r8, 0x000(r9)            // CTRL = EN=1 / 单次 / 内部时钟

    addi  r13, r0, 1000
    lw    r8, 0x008(r9)            // ALU t0
    sw    r8, 0x2000(r0)            // 先落盘：循环里就不再占寄存器
alu_loop:
    addi  r1,  r1,  1
    addi  r2,  r2,  1
    addi  r3,  r3,  1
    addi  r4,  r4,  1
    addi  r5,  r5,  1
    addi  r6,  r6,  1
    addi  r7,  r7,  1
    addi  r10, r10, 1
    addi  r11, r11, 1
    addi  r12, r12, 1
    addi  r14, r14, 1
    addi  r15, r15, 1
    addi  r13, r13, -1
    bneq  r13, r0, @alu_loop
    lw    r8, 0x008(r9)            // ALU t1
    sw    r8, 0x2004(r0)

    lui   r10, 0x0800              // r10 = 0x0080_0000（lui 左移 12 位）
    addi  r6, r0, 256
    addi  r7, r0, 0x1234
    lw    r8, 0x008(r9)            // WR t0
    sw    r8, 0x200C(r0)
wr_loop:
    sw    r7, 0x1000(r10)
    addi  r10, r10, 4
    addi  r6, r6, -1
    bneq  r6, r0, @wr_loop
    lw    r8, 0x008(r9)            // WR t1
    sw    r8, 0x2010(r0)
    addi  r6, r0, 256
    sw    r6, 0x2014(r0)
    lw    r11, 0x0FFC(r10)         // 循环后 r10 = base+0x400；0x0FFC 处 = 最后写的那个字
    sw    r11, 0x2024(r0)

    lui   r10, 0x0800
    addi  r6, r0, 256
    lw    r8, 0x008(r9)            // RD t0
    sw    r8, 0x2018(r0)
rd_loop:
    lw    r11, 0x1000(r10)
    addi  r10, r10, 4
    addi  r6, r6, -1
    bneq  r6, r0, @rd_loop
    lw    r8, 0x008(r9)            // RD t1
    sw    r8, 0x201C(r0)
    addi  r6, r0, 256
    sw    r6, 0x2020(r0)
    sw    r11, 0x2028(r0)           // 最后一个读到的字

/* [4] 收尾：指令数常量 + SDRAM STATUS + marker */
    addi  r11, r0, 14000           // ALU 循环指令数 = 14 x 1000
    sw    r11, 0x2008(r0)
    lw    r11, -0x17F8(r0)         // 0xFFFF_E808 = SDRAM 配置口 +0x08 STATUS
    sw    r11, 0x202C(r0)

    lui   r11, 0xDEADB             // 0xDEAD_B000
    addi  r11, r11, 0xEEF          // -> 0xDEAD_BEEF
    sw    r11, 0x2030(r0)
hang:
    jal   zero, zero, @hang        // 停在这儿（别跑进全 0 区，免得行为靠运气）
