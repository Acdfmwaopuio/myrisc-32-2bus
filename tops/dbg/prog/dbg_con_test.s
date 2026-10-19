//=============================================================================
// dbg_con_test.s —— 调试控制台（P3.5）的最小组件测试程序
//
// 用途：`make dbg-sim`（tbs/dbg-tb.v）把它流式下载进 RAM、RESET 之后，用
// 0x04 CON 命令把字符收回来，逐字节比对 "Hi\n"。
//
// 它故意**链接真正的 devices/dbg-con/dbg_con.s**（不是自己内联一份），
// 这样仿真同时验两件事：
//   1. RTL 那条路：CPU 执行 csrrw 写 CSR 15 → DM 捞字符 → 主机能读到；
//   2. 程序侧那 36 字节（9 条指令）的汇编原语（CSR 轮询 + 有界超时 + 写）真的能用。
//
// 汇编（由 Makefile 的 dbg_con_hex 规则做，注意**程序在前、helper 在后**：
// 复位向量硬连线到 0，入口必须是镜像的第一个字）：
//   tools/assembler/bin/myrisc32-none-abi-as \
//       -i tops/dbg/prog/dbg_con_test.s -i devices/dbg-con/dbg_con.s \
//       -o /tmp/dbg_con_prog.hex -f hex
//=============================================================================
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
