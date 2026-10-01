//=============================================================================
// led_flow.s -- 流水灯：4 颗板载 LED 逐颗点亮、首尾相接循环流动
//
//   下载并运行（**不需要重新综合**，用的是同一个比特流）：
//       python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow.s --secs 20
//
// 硬件路径（为什么是这一条）
// -------------------------
//   CPU `sw` 到 0xFFFF_F800  ->  gpio_dev.odr[3:0]
//   pico_dbg_top.v          :   assign led = gpio_odr[3:0];
//   dbg.cst                 :   led[0..3] = pin 15,16,17,18（LED0..LED3）
//
//   板载 LED 是**低电平点亮**，所以 ODR 的某一位写 0、对应的 LED 亮。
//   要"只有第 k 颗亮"，ODR[3:0] 就得是 0xF 去掉第 k 位，即 0xE / 0xD / 0xB / 0x7。
//
// 怎么算出来的
// -----------
//   用一个 one-hot 的"亮灯位" m（1,2,4,8），输出值直接取它 4 位的反：ODR = 0xF - m。
//   因为 m 是 one-hot 且 ≤ 8，0xF - m 恰好等于 4 位取反，不需要 xor/not：
//       m=1 -> 0xE(LED0)  m=2 -> 0xD(LED1)  m=4 -> 0xB(LED2)  m=8 -> 0x7(LED3)
//   每步 m += m（左移一位），溢出到 0x10 就回到 1（首尾相接）。
//
//   本程序只碰 ODR 的低 4 位，高 4 位恒为 0 —— 那 4 位引出在
//   gpio[7:4] = pin 48/51/54/56（LCD_DEN 和 MAX98357A 的 I2S 三根线），
//   流水灯不该去搅它们，所以让它们安静地保持低电平。
//
// 延时（数值是**算出来的**，不是试出来的）
// ---------------------------------------
//   两级空转循环，DLY_OUTER/DLY_INNER 是唯一的节奏旋钮：改大就慢、改小就快。
//   内层循环 = `addi` + `bneq` 两条，仿真实测 **19.86 拍/次**，即 ≈10 拍/指令 ——
//   微码取指公操作的固定开销很大，所以**不能按 IPC 粗估**（粗估 4.5 拍/次，
//   差了 4.4 倍；照粗估填数，板上会慢成 1 秒/颗）。
//   板上 27MHz 直连时：
//       每颗灯驻留 = DLY_OUTER * DLY_INNER * 19.86 / 27e6 秒
//       14 * 20000 * 19.86 / 27e6 = 5.56e6 拍 = 0.206 秒
//   整圈 4 颗约 0.82 秒。想更快就减 DLY_OUTER（改成 7 即约 0.1 秒/颗）。
//
// 汇编：
//   tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/led_flow.s \
//        -o /tmp/led_flow.hex -f hex
//
// 寄存器用法：r2=外层延时  r3=内层延时  r4=掩码0xF  r5=输出值  r6=亮灯位  r7=回卷比较值
//=============================================================================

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
