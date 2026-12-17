
	.org 0x00000000
start:
	addi  r2, r0, 0x0F00		// r2 = 结果块基址

// T0: ODR 复位值
	lw    r4, -0x800(r0)		// ODR
	sw    r4, 0(r2)

// T1: ODR=0xFF -> IDR（8 位全部释放，靠弱上拉给高）
	addi  r4, r0, 0x00FF
	sw    r4, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)		// IDR
	sw    r4, 4(r2)

// T2: ODR=0x00 -> IDR（8 位全部强驱动低）
	sw    r0, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 8(r2)

// T3: ODR=0xA5 -> IDR（逐位独立：1 靠上拉，0 强低）
	addi  r4, r0, 0x00A5
	sw    r4, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 12(r2)

// T4: ODR 回读（读 ODR 读到的是"我写的"，不是引脚）
	lw    r4, -0x800(r0)
	sw    r4, 16(r2)

// T5/T6: 走交替图案，抓相邻位串扰
	addi  r4, r0, 0x0055
	sw    r4, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 20(r2)

	addi  r4, r0, 0x00AA
	sw    r4, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 24(r2)

// T7: 未实现偏移 +0x08 必须读 0（精确译码）
	lw    r4, -0x7F8(r0)		// 0xFFFF_F808
	sw    r4, 28(r2)

// T8: 往未实现偏移写，不该动 ODR
	addi  r4, r0, 0x0055
	sw    r4, -0x800(r0)		// 先把 ODR 置成已知的 0x55
	addi  r4, r0, 0x5A5A
	sw    r4, -0x7F8(r0)		// 写 +0x08（未实现，应被忽略）
	lw    r4, -0x800(r0)		// 再读 ODR
	sw    r4, 32(r2)

// T9: 同一个值连写 3 次（幂等；多持一拍 valid 不该写坏）
	addi  r4, r0, 0x0033
	sw    r4, -0x800(r0)
	sw    r4, -0x800(r0)
	sw    r4, -0x800(r0)
	lw    r4, -0x800(r0)
	sw    r4, 36(r2)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 40(r2)

// T10: 收尾再验一遍上拉
	addi  r4, r0, 0x00FF
	sw    r4, -0x800(r0)
	jal   r1, r0, @settle
	lw    r4, -0x7FC(r0)
	sw    r4, 44(r2)

// 自检完成标志
	addi  r4, r0, 1
	sw    r4, 60(r2)		// +0x3C = 1

/* 逐位游走：给"引脚顺序"做人工确认用 */
walk:
	addi  r6, r0, 1			// ODR 初值 = 0x01
	addi  r7, r0, 8			// 还有 8 位要走
walk_l:
	sw    r6, -0x800(r0)
	jal   r1, r0, @dly
	add   r6, r6, r6		// 左移一位
	addi  r7, r7, -1
	bneq  r7, r0, @walk_l
	jal   zero, r0, @walk		// 8 位走完，从头再来

/* 子程序 */

// 短延时：等同步器（两拍）和引脚电平稳定
settle:
	addi  r5, r0, 40
s1:	addi  r5, r5, -1
	bneq  r5, r0, @s1
	jalr  zero, r1, 0

// 长延时：约 0.4 秒 @13.5MHz（游走用；只为肉眼/表可读，不要求准）
dly:
	addi  r8, r0, 60
d1:	addi  r9, r0, 20000
d2:	addi  r9, r9, -1
	bneq  r9, r0, @d2
	addi  r8, r8, -1
	bneq  r8, r0, @d1
	jalr  zero, r1, 0
