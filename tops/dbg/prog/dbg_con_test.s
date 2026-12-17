	.org 0x0
start:
	li   a0, 0x48		// 'H'
	jal  ra, r0, @dbg_putc
	li   a0, 0x69		// 'i'
	jal  ra, r0, @dbg_putc
	li   a0, 0x0A		// '\n'
	jal  ra, r0, @dbg_putc
	// 先等 '\n' 真的被主机取走（内联轮询，测试专用），保证下面那组"不守规矩"的
	// 连写发生在主机安静的时候 —— 这样覆盖/丢弃计数才是确定的。
	li   t0, 30000
waitnl:
	csrr t1, zero, 15
	andi t1, t1, 1
	bneq t1, r0, @burst
	addi t0, t0, -1
	bneq t0, r0, @waitnl
burst:
	// 再**故意不等 ready** 连写三个字符（模拟"程序不守规矩"）：DM 只留最后一个，
	// 前两个计入丢弃计数。tb 用这一段验证覆盖 + 丢弃计数（不接 ready 的那条路）。
	li   a0, 0x41		// 'A'
	csrrw zero, a0, zero, 15
	li   a0, 0x42		// 'B'
	csrrw zero, a0, zero, 15
	li   a0, 0x43		// 'C'
	csrrw zero, a0, zero, 15
done:
	jal  zero, r0, @done	// 打完就原地转圈（测试只关心那几个字符）
