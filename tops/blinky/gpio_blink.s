	// GPIO 点灯测试 —— 对应 gpio_reg.v 里的 8 位准双向 GPIO
	//   寄存器 0xFFFF_F800（+0x00 ODR 写 / +0x04 IDR 读），8 根引脚是
	//   pin 79/86/49/55/48/51/54/56；而 pico_dbg_top.v 把 **ODR[3:0] 镜像到
	//   led[3:0] = pin 15..18**（板载 LED，**低电平点亮**）。
	//
	// ⚠ 本程序只写 ODR 的 bit0（sw 1 / sw 0），所以实际现象是
	//      **LED0 在闪，LED1..3 常亮**（ODR[3:1]=0 是"强拉低"= 点亮），
	//   并不是"单颗 LED 闪"。想要单颗流动得写 0x0E/0x0D/0x0B/0x07 这种值
	//   —— 见 tops/dbg/prog/led_flow.s。
	//
	//   新内存图（doc/dma-design.md §3）：MMIO 在 0xFFFF_8000-0xFFFF_FFFF，
	//   从 r0 出发的 16 位符号扩展偏移 -0x800 正好够到，**不再需要 lui/addi 造基址**。
	//
	// 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
	//         （doc/assembly_syntax.md 里写的 `sw rs2, rs1, imm` 是反的）
	// 注意 2：延时用内联循环，不调子程序。
	//         曾经的理由是"2F-jal / 20-jalr 的写回用了未定义宏 `abus_sel_dtmp`，
	//         返回地址恒为 0" —— **那个 bug 早已修掉**。回归测试见 tbs/jal-tb.v
	//         （`make jal-tb`）：`jal rd, r0, off` 会正确写回 pc+4；真的拿 jal/jalr
	//         做子程序调用的例子见 tops/dbg/prog/blink_half.s。
	//         这里保持内联只是因为更短，**不是**因为 jal 不能用。
	//
	// 汇编：
	//   tools/assembler/bin/myrisc32-none-abi-as -i tops/blinky/gpio_blink.s \
	//        -o /tmp/gpio_blink.hex -f hex

	.org 0x00
start:
loop:
	addi r1, r0, 1
	sw   r1, -0x800(r0)      // mem[0xFFFF_F800] = 1 -> gpio = 1
	lui  r2, 0x20            // 延时计数（约 0.6s @27MHz）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1

	addi r1, r0, 0
	sw   r1, -0x800(r0)      // mem[0xFFFF_F800] = 0 -> gpio = 0
	lui  r2, 0x20
dly0:
	addi r2, r2, -1
	bneq r2, r0, @dly0

	jal  zero, r0, @loop     // 回到 loop（rd=zero，jal 只当跳转用）
