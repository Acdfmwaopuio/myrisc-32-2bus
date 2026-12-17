
#define DLY_OUTER 14
#define DLY_INNER 20000

	.org 0x00000000
start:
	addi r4, r0, 0x0F		// r4 = 4 位掩码
	addi r6, r0, 1			// r6 = 亮灯位，从 LED0 开始
	addi r7, r0, 0x10		// r7 = 回卷比较值（m 左移出低 4 位）

loop:
	sub  r5, r4, r6			// r5 = 0xF - m = m 的 4 位反（低电平点亮）
	sw   r5, -0x800(r0)		// ODR = r5  ->  led[3:0] = r5[3:0]

	addi r2, r0, DLY_OUTER		// ---- 延时：r2 趟，每趟 r3 次 ----
dl_o:
	addi r3, r0, DLY_INNER
dl_i:
	addi r3, r3, -1
	bneq r3, r0, @dl_i
	addi r2, r2, -1
	bneq r2, r0, @dl_o

	add  r6, r6, r6			// m <<= 1
	beq  r6, r7, @wrap		// m 溢出到 0x10 -> 回到 LED0
	jal  zero, r0, @loop

wrap:
	addi r6, r0, 1
	jal  zero, r0, @loop
