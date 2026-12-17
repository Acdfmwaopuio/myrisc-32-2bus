
/* MMIO */
/* 新内存图下 r0 + 负立即数直达 MMIO，所以直接写成负数常量：
 *   0xFFFF_F800 = -0x800，偏移就是寄存器下标（按 addr[4:2] 译码）。
 *   ⚠ 别写成 (0xFFFFF800)：C 的 int 装不下 0xFFFFF800 那个正值。 */
#define GPIO_BASE ((volatile unsigned int *)(-0x800))
#define R_ODR 0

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

		/* 延时：o 趟，每趟 i 次 */
		for (o = 0; o < DLY_OUTER; o = o + 1) {
			for (i = 0; i < DLY_INNER; i = i + 1) {
			}
		}

		/* m <<= 1；溢出到 0x10 就回到 LED0，首尾相接 */
		m = m + m;
		if (m == M_WRAP)
			m = M_FIRST;
	}
}
