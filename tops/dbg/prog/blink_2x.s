
	.org 0x00
start:
loop:
	addi r1, r0, 1
	sw   r1, -0x800(r0)      // mem[0xFFFF_F800] = 1 -> gpio = 1
	lui  r2, 0x10            // 延时计数 = 0x10000（gpio_blink 是 0x20000）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1

	addi r1, r0, 0
	sw   r1, -0x800(r0)      // mem[0xFFFF_F800] = 0 -> gpio = 0
	lui  r2, 0x10
dly0:
	addi r2, r2, -1
	bneq r2, r0, @dly0

	jal  zero, r0, @loop     // 回到 loop（rd=zero，jal 只当跳转用）
