	// blink_half（jal 版）—— 延时改成用 `jal` 调用的子程序
	//
	//   jal  r1, r0, @dly     调用（r1 = 返回地址）
	//   jalr zero, r1, 0      返回
	//
	// 返回地址若是 0，jalr 会跳回 0 从头重启、节奏立刻乱 —— 所以"LED 还能按
	// 1/2 频率稳定地闪"本身就说明 jal 的链接与 jalr 的返回都是好的。
	//
	// 节奏与原来一致：延时计数 0x0004_0000（`lui r3, 0x40`），是 gpio_blink 的 1/2。
	// 寄存器：r10=GPIO 地址  r3=延时计数  r4=写进 GPIO 的值  r1=ra  r2=循环计数

	.org 0x00
start:
	lui  r10, 0x10           // r10 = 0x0001_0000
	addi r10, r10, 0x800     // r10 = 0x0001_0800 (GPIO 寄存器)
	lui  r3, 0x40            // r3 = 0x0004_0000：延时计数

loop:
	addi r4, r0, 1
	sw   r4, 0(r10)          // gpio = 1
	jal  r1, r0, @dly        // 调用延时子程序
	addi r4, r0, 0
	sw   r4, 0(r10)          // gpio = 0
	jal  r1, r0, @dly
	jal  zero, r0, @loop     // 回到 loop

dly:
	addi r2, r3, 0           // r2 = r3（每次调用重装计数）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1
	jalr zero, r1, 0         // 返回
