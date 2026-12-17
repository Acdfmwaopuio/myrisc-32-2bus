
	.org 0x00
start:
	lui  r3, 0x40            // r3 = 0x0004_0000：延时计数

loop:
	addi r4, r0, 1
	sw   r4, -0x800(r0)      // gpio = 1
	jal  r1, r0, @dly        // 调用延时子程序
	addi r4, r0, 0
	sw   r4, -0x800(r0)      // gpio = 0
	jal  r1, r0, @dly
	jal  zero, r0, @loop     // 回到 loop

dly:
	addi r2, r3, 0           // r2 = r3（每次调用重装计数）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1
	jalr zero, r1, 0         // 返回
