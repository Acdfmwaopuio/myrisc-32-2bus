/*=============================================================================
 * main.c -- bootloader 的示例载荷：4 颗板载 LED 流水
 *
 *   boot/mkexe.sh            # -> boot/build/main.exe（裸二进制，156 字节）
 *
 * 它同时是"载荷规范"的活样板（规范细节见 boot/README.md）：
 *
 *   1. **链接到 0x4000、入口也在 0x4000**（= 镜像第一个字节）。
 *      crt0（qbe 后端插进来的那段）把 sp 设成 0x4000，栈**向下**长进
 *      block0 的 0x2000-0x3FFF —— 所以载荷自己绝不能去用 block0，
 *      那里是 bootloader 和栈的地盘。
 *
 *   2. **整份载荷必须落在 0x4000-0xBFFF**（data1-4，各 8K，共 32KB；
 *      2026-10-17 由 16KB 加深）。超出 0xC000 就是未译码空洞，而北桥对
 *      空洞是"静默成功"（done=ready=1）—— 读写不报错、只是全部丢失，
 *      症状是"能跑，但一访问大数组就算错"。mkexe.sh 会拦这个。
 *
 *   3. **不能出现 `*` `/` `%`**：默认比特流把乘除单元裁掉了
 *      （alu.v:62 的 `ifdef USE_MULDIV`），用了就是运行期跑飞。
 *
 * 现象（和 tops/dbg/prog/led_flow_c.c 完全一样，只是那份链在 0x0）
 * ---------------------------------------------------------------
 *   CPU `sw` 到 0xFFFF_F800 -> gpio_reg.odr[3:0]
 *   pico_dbg_top.v `assign led = gpio_odr[3:0]` -> pin 15/16/17/18（LED0..LED3）
 *   板载 LED **低电平点亮**，所以"只让第 k 颗亮"就是 ODR[3:0] = 0xF - m，
 *   m 是 one-hot 的亮灯位（1/2/4/8）。每步 m += m，溢出到 0x10 回到 1。
 *
 *   只碰 ODR 低 4 位：高 4 位引在 gpio[7:4] = pin 48/51/54/56
 *   （LCD_DEN 和 MAX98357A 的 I2S），写 0 让它们安静。
 *
 * 节奏
 * ----
 *   两级空转循环。延时数值的**标定过程**写在 tops/dbg/prog/led_flow_c.c 的
 *   头部（仿真测斜率：内层 57 拍/次、外层固定 182 拍，27MHz 下 ≈0.207 秒/颗）。
 *   这里不重复那份推导 —— 那支程序本来就是这套节奏的标定台。
 *   想改快慢就改 DLY_OUTER：14 -> 0.207 秒/颗，7 -> 0.104 秒/颗。
 *===========================================================================*/

/* r0 + 负立即数直达 MMIO：0xFFFF_F800 = -0x800（gpio_reg）。
 * ⚠ 别写成 (0xFFFFF800)：C 的 int 装不下那个正值。 */
#define GPIO_BASE ((volatile unsigned int *)(-0x800))
#define R_ODR 0

#ifndef DLY_OUTER
#define DLY_OUTER 14
#endif
#ifndef DLY_INNER
#define DLY_INNER 7000
#endif

#define M_FIRST 1u
#define M_WRAP  0x10u
#define M_MASK  0x0Fu

void main(void)
{
	unsigned int m;
	unsigned int o;
	unsigned int i;

	m = M_FIRST;

	for (;;) {
		GPIO_BASE[R_ODR] = M_MASK - m;

		for (o = 0; o < DLY_OUTER; o = o + 1) {
			for (i = 0; i < DLY_INNER; i = i + 1) {
				/* 空转。不访存是**故意的**：这样循环体就是
				 * addi + bneq 两条，拍数可数，也能对得上
				 * led_flow_c.c 里那份标定。 */
			}
		}

		m = m + m;
		if (m == M_WRAP)
			m = M_FIRST;
	}
}
