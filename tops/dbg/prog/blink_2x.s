	// blink 变体 —— 频率是 tops/blinky/gpio_blink.s 的 **2 倍**（周期减半）
	//
	// 与 gpio_blink.s 的唯一差别是两处延时立即数：lui r2, 0x10（原来是 0x20）。
	// 汇编器里 lui 装进去的是 (X/16)<<16：
	//     0x20 -> r2 = 0x0002_0000 = 131072 趟
	//     0x10 -> r2 = 0x0001_0000 =  65536 趟   ← 正好一半，所以延时减半
	// 整份镜像 44 字节，逐字节只差 2 个字节（偏移 10 和 30 的立即数 02->01）。
	//
	// 这份程序是用来演示"换程序不重综合"的：主机把它流式下载进 RAM，
	// 再 RESET，CPU 就从 PC=0 开始跑这一份。同一个比特流，LED 的节奏变了。
	//
	// 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
	// 注意 2：延时用内联循环，不调子程序。
	//         曾经的理由是"jal 的返回地址写回用了未定义宏" —— **那个 bug 早已
	//         修掉**（`make jal-tb` 回归通过）。这里内联只是因为更短。
	//         注意"LED 闪烁"这件事本身在新比特流上要打个折：ODR[3:0] 被镜像到
	//         led[3:0]=pin15..18 且低电平点亮，而本程序只写 ODR 的 bit0，
	//         所以是 **LED0 闪、LED1..3 常亮**（详见 tops/blinky/gpio_blink.s）。
	//
	// 汇编：
	//   tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/blink_2x.s \
	//        -o /tmp/blink_2x.hex -f hex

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
