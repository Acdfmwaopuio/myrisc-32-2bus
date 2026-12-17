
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
