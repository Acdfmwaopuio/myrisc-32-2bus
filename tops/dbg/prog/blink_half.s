	// blink 变体 —— 频率是 tops/blinky/gpio_blink.s 的 **1/2**（周期加倍）
	//
	// 与 gpio_blink.s 的唯一差别是两处延时立即数：lui r2, 0x40（原来是 0x20）。
	// 汇编器里 lui 装进去的是 (X/16)<<16：
	//     0x20 -> r2 = 0x0002_0000 = 131072 趟
	//     0x40 -> r2 = 0x0004_0000 = 262144 趟   ← 正好两倍，所以延时加倍
	// 整份镜像 52 字节，逐字节只差 2 个字节（偏移 18 和 38 的立即数 02->04）。
	//
	// 提醒：基线的半个周期本来就有一秒多（注释写"约 0.6s @27MHz"，而板上 CPU 是
	// 13.5MHz 二分频，实际更长），所以这一份的整周期可能到数秒 —— 跑 5 秒大概只
	// 能看见一两次翻转，这是正常的，不是没跑。
	//
	// 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
	// 注意 2：延时用内联循环，不调子程序（jal 的返回地址写回用了未定义宏，
	//         `jal zero, ...` 只当跳转用则不受影响）
	//
	// 汇编：
	//   tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/blink_half.s \
	//        -o /tmp/blink_half.hex -f hex

	.org 0x00
start:
	lui  r10, 0x10           // r10 = 0x0001_0000
	addi r10, r10, 0x800     // r10 = 0x0001_0800 (GPIO 寄存器)

loop:
	addi r1, r0, 1
	sw   r1, 0(r10)          // mem[r10] = 1  -> gpio = 1
	lui  r2, 0x40            // 延时计数 = 0x40000（gpio_blink 是 0x20000）
dly1:
	addi r2, r2, -1
	bneq r2, r0, @dly1

	addi r1, r0, 0
	sw   r1, 0(r10)          // mem[r10] = 0  -> gpio = 0
	lui  r2, 0x40
dly0:
	addi r2, r2, -1
	bneq r2, r0, @dly0

	jal  zero, r0, @loop     // 回到 loop（rd=zero，jal 只当跳转用）
