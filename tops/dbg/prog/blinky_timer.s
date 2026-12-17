
#define TGT_HI  6591		// TARGET = (TGT_HI << 12) + TGT_LO = 27,000,000 拍
#define TGT_LO  3264		// 27e6 @ 27MHz = 1.000000 s/颗
#define K       176		// 每步的固定开销（拍）—— **仿真量出来的**，见文件末尾

	.org 0x00000000
start:
	li   r9, -0x1400		// r9 = 0xFFFF_EC00（定时器通道 0）
	addi r4, r0, 0x0F		// r4 = 低 4 位掩码
	addi r6, r0, 1			// r6 = 亮灯位，从 LED0 开始
	addi r7, r0, 0x10		// r7 = 回卷比较值（m 左移出低 4 位）

loop:
	sub  r5, r4, r6			// r5 = 0xF - m = m 的 4 位反（低电平点亮）
	sw   r5, -0x800(r0)		// ODR = r5  ->  led[3:0] = r5[3:0]

	// 用定时器通道 0 等一个**正好 LOAD 拍**的间隔
	sw   r0, 0x08(r9)		// COUNT0 = 0
	lui  r1, TGT_HI			// r1 = TARGET - K
	addi r1, r1, TGT_LO
	addi r1, r1, -K
	sw   r1, 0x04(r9)		// LOAD0 = TARGET - K
	li   r1, 1
	sw   r1, 0x0C(r9)		// STATUS0 = 1：清上一轮的到期标志（W1C）
	li   r1, 1
	sw   r1, 0x00(r9)		// CTRL0 = EN（单次；COUNT==0 -> 自动装载 LOAD）

poll:
	lw   r1, 0x0C(r9)		// 读到 EXPIRED=1 就说明 LOAD 拍到点了
	beq  r1, r0, @poll

	// 下一颗灯
	add  r6, r6, r6			// m <<= 1
	beq  r6, r7, @wrap		// m 溢出到 0x10 -> 回到 LED0
	jal  zero, r0, @loop
wrap:
	addi r6, r0, 1
	jal  zero, r0, @loop

