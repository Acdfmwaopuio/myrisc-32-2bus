/*=============================================================================
 * led_flow_c.c -- 流水灯（**C 版**）：4 颗板载 LED 逐颗点亮、首尾相接循环流动
 *
 *   python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow_c.c --secs 20
 *
 * 和 led_flow.s 的关系
 * -------------------
 *   现象与 led_flow.s **完全一样**，只是源码换成 C —— 走的是
 *   cproc -> qbe -> 汇编器 这条链（和 breath_dma.c 同一条），
 *   所以它顺带验证了"C 工具链能编出带循环/延迟的裸机程序"。
 *   两支程序用的是**同一个比特流**，不需要重新综合。
 *
 * 硬件路径（为什么是这一条）
 * -------------------------
 *   CPU `sw` 到 0xFFFF_F800  ->  gpio_reg.odr[3:0]
 *   pico_dbg_top.v          :   assign led = gpio_odr[3:0];
 *   dbg.cst                 :   led[0..3] = pin 15,16,17,18（LED0..LED3）
 *
 *   板载 LED 是**低电平点亮**，所以 ODR 的某一位写 0、对应的 LED 就亮。
 *   要让"只有第 k 颗亮"，ODR[3:0] 就是 0xF 去掉第 k 位，即 0xE/0xD/0xB/0x7。
 *   用一个 one-hot 的"亮灯位" m（1,2,4,8），输出值直接取它 4 位的反：
 *   ODR = 0xF - m —— m 是 one-hot 且 ≤ 8，0xF - m 恰好等于 4 位取反，
 *   不需要 xor/not，也就不需要动 ALU 之外的东西。
 *   每步 m += m（左移一位），溢出到 0x10 就回到 1（首尾相接）。
 *
 *   本程序只碰 ODR 的低 4 位，高 4 位恒为 0 —— 那 4 位引出在
 *   gpio[7:4] = pin 48/51/54/56（LCD_DEN 和 MAX98357A 的 I2S 三根线），
 *   流水灯不该去搅它们，所以让它们安静地保持低电平。
 *   （gpio_reg 复位后 ODR = 0 = 8 个脚全部强拉低，所以"保持低"就是不复位后的
 *    缺省状态，本程序写 0x0E..0x07 也一直把它们摁在低电平。）
 *
 * 延时（数值是**算出来的**，不是试出来的）
 * ---------------------------------------
 *   两级空转循环，DLY_OUTER / DLY_INNER 是唯一的节奏旋钮：改大就慢、改小就快。
 *   内层循环的实测拍数见下面的 DLY_INNER 注释（是按反汇编数出来的，
 *   并且对每条指令的取指功操作开销都算过）。**不能按 IPC 粗估** ——
 *   微码取指公操作的固定开销很大（约 10 拍/指令），照 IPC 估会差好几倍。
 *
 *   ⚠ 默认构建（alu.v:62）把乘除单元裁掉了，所以这里**不能出现 `*` / `/` / `%`**：
 *     本程序全靠 `m + m` 与常数比较，一条乘除都没有。
 *
 * 汇编 / 上板
 * ----------
 *   # 只编译（产物是字节级 hex；板上用调试器下载时 dbg_host.py 会自己编）
 *   tools/cproc-qbe-cc/cproc/cproc -emit-qbe tops/dbg/prog/led_flow_c.c -o /tmp/led.ssa
 *   tools/cproc-qbe-cc/qbe-1.2/qbe -o /tmp/led.asm /tmp/led.ssa
 *   # crt0 是**第一个输入**（复位向量硬连线到 0，段基址按命令行顺序分配）
 *   tools/assembler/bin/myrisc32-none-abi-as \
 *       -i tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s \
 *       -i /tmp/led.asm -o /tmp/led.hex -f hex
 *
 *   # 下载并运行（同一个比特流，不用重新综合）
 *   python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow_c.c --secs 20 --restore
 *
 *   # 想让它当"上电缺省镜像"（一上电就跑，需要重新综合）
 *   cd tops/dbg && make build_save=1 \
 *       prog=../../tools/../tops/dbg/prog/led_flow_c.hex
 *   （prog 要的是**汇编器产出的 hex**，不是 .c；见文件末尾的说明。）
 *===========================================================================*/

/* ---- MMIO ---- */
/* 新内存图下 r0 + 负立即数直达 MMIO，所以直接写成负数常量：
 *   0xFFFF_F800 = -0x800，偏移就是寄存器下标（按 addr[4:2] 译码）。
 *   ⚠ 别写成 (0xFFFFF800)：C 的 int 装不下 0xFFFFF800 那个正值。 */
#define GPIO_BASE ((volatile unsigned int *)(-0x800))
#define R_ODR 0

/* 每颗灯驻留多久。两级循环，改这两个数就改快慢。
 *
 * 内层循环的代价是**仿真实测**出来的（test-instr/autotest/run_led_flow.sh）：
 * 用 DLY_INNER = 200 / 400 各跑一遍取斜率，把"外层每趟固定开销"和"内层每次
 * 迭代"分开，得到
 *      内层每迭代 C = 57.00 拍        外层每趟固定开销 A = 182.00 拍
 * 于是    每颗灯驻留 = DLY_OUTER * (A + DLY_INNER * C)
 *      14 * (182 + 7000 * 57) = 5,588,548 拍
 * 板上 27MHz 直连（dbg_reload=233）：
 *      每颗灯 ≈ 0.207 秒，整圈 4 颗 ≈ 0.83 秒
 * 想更快就减 DLY_OUTER（改成 7 就约 0.104 秒/颗）。改完这两个数不用重跑仿真，
 * 按上面的式子重算即可；要重新标定就跑一次 run_led_flow.sh。
 *
 * ⚠ 这里的 57 拍/迭代 = **约 9.5 拍/指令**（内层循环展开成 6 条指令）。
 *   微码取指公操作的固定开销很大，所以**绝不能按 IPC 粗估** ——
 *   led_flow.s 头部记过这个坑：按 IPC 估会差 4.4 倍，照估的数填进去板上会慢成 1 秒/颗。
 *
 * 用 #ifndef 包着，仿真时可以 -D 缩一份短的（和 breath_dma.c 的 HOLD/SLOTS 一个套路）。 */
#ifndef DLY_OUTER
#define DLY_OUTER 14
#endif
#ifndef DLY_INNER
#define DLY_INNER 7000
#endif

/* 亮灯位（one-hot）：1 -> LED0  2 -> LED1  4 -> LED2  8 -> LED3 */
#define M_FIRST 1u
#define M_WRAP  0x10u		/* m 左移出低 4 位就是 0x10，用它判回卷 */

/* 4 位掩码：ODR = 0xF - m 就是"只让第 k 颗亮" */
#define M_MASK  0x0Fu

void main(void)
{
	unsigned int m;
	unsigned int o;
	unsigned int i;

	m = M_FIRST;

	for (;;) {
		/* 只让第 m 位对应的灯亮（低电平点亮 => 写 0 亮） */
		GPIO_BASE[R_ODR] = M_MASK - m;

		/* ---- 延时：o 趟，每趟 i 次 ---- */
		for (o = 0; o < DLY_OUTER; o = o + 1) {
			for (i = 0; i < DLY_INNER; i = i + 1) {
				/* 空转。为了让这层循环不被优化掉、也为了让
				 * 拍数**可数**，这里不放任何访存 —— 全靠编译器
				 * 把 o/i 放在寄存器里，循环体就是 addi + bneq。
				 * （qbe 不做死循环消除，实测生成的就是这两条。） */
			}
		}

		/* m <<= 1；溢出到 0x10 就回到 LED0，首尾相接 */
		m = m + m;
		if (m == M_WRAP)
			m = M_FIRST;
	}
}
