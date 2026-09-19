	// GPIO 点灯测试 —— 对应 north_bridge 里的简单 GPIO
	//   gpio = pin15，寄存器地址 0x0001_0800，只有 bit0 引出
	//   往该地址 sw bit0=1 / 0 即可看到引脚翻转
	//
	// 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
	//         （doc/assembly_syntax.md 里写的 `sw rs2, rs1, imm` 是反的）
	// 注意 2：延时用内联循环，不调子程序 —— 当前微码里 2F-jal / 20-jalr 的
	//         写回用了未定义宏 `abus_sel_dtmp`，返回地址恒为 0；
	//         `jal zero, ...` 只当跳转用则不受影响。
	//
	// 汇编：
	//   tools/assembler/bin/myrisc32-none-abi-as -i tops/gpio_blink.s -o tops/gpio_blink.hex -f hex

	.org 0x00
start:
	lui  r10, 0x10           // r10 = 0x0001_0000
	addi r10, r10, 0x800     // r10 = 0x0001_0800 (GPIO 寄存器)

loop:
	addi r1, r0, 1
	sw   r1, 0(r10)          // mem[r10] = 1  -> gpio = 1
	lui  r2, 0x20            // 延时计数（约 0.6s @27MHz）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1

	addi r1, r0, 0
	sw   r1, 0(r10)          // mem[r10] = 0  -> gpio = 0
	lui  r2, 0x20
dly0:
	addi r2, r2, -1
	bneq r2, r0, @dly0

	jal  zero, r0, @loop     // 回到 loop（rd=zero，jal 只当跳转用）
