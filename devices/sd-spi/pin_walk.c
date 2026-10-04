/*=============================================================================
 * pin_walk.c -- 慢速"引脚走访"：把 4 根 SPI 脚轮流高/低翻转，串口报号
 *
 *   用途：**用万用表在卡那边认线**。
 *   程序把 4 根脚一根一根地以 ~0.7Hz 翻 4 次（每根约 6 秒），
 *   同时往用户串口打印"现在翻的是哪一根"。
 *   你把表笔点在卡的某个触点上，看它跟着哪一段报号跳 —— 就认出来了。
 *
 *   建议顺序：
 *     1) 卡先别插（或插着也行），表笔放 FPGA 排针上，确认 4 根都能跳
 *     2) 再把表笔移到卡的触点上，逐个触点试，记下"触点 N 跟着 pin XX 跳"
 *     3) 期望结果：
 *          触点 2 = DAT3/CS   <- FPGA pin 51
 *          触点 3 = CMD/MOSI  <- FPGA pin 55
 *          触点 5 = CLK       <- FPGA pin 48
 *          触点 7 = DAT0/MISO <- FPGA pin 49
 *        （触点编号见 SD 规范；microSD 编号与全尺寸 SD 卡**不同**，别照抄）
 *
 *   注意：翻转时其余三根都保持在"释放"（= 上拉到高），所以不会打架。
 *===========================================================================*/

#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

#define GPIO_ODR  (*(volatile unsigned int *)(-0x800))
#define GPIO_IDR  (*(volatile unsigned int *)(-0x7FC))

/* 定时器通道 0 -> 自由运行周期计数器（每拍减 1） */
#define TMR_CTRL  (*(volatile unsigned int *)(-0x1400))
#define TMR_LOAD  (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT (*(volatile unsigned int *)(-0x13F8))

/* gpio 位号（见 tops/dbg/dbg.cst） */
#define B_MISO 2		/* pin 49 */
#define B_MOSI 3		/* pin 55 */
#define B_SCK  4		/* pin 48 */
#define B_CS   5		/* pin 51 */

static void uart_putc(int c)
{
	while ((UART_STAT & 1u) == 0) {
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void uart_puts(char *s)
{
	while (*s)
		uart_putc((int)*s++);
}

static void uart_hex4(int d)
{
	if (d < 10)
		uart_putc('0' + d);
	else
		uart_putc('a' + d - 10);
}

static void uart_hex(unsigned int v, int digits)
{
	int i;
	for (i = (digits << 2) - 4; i >= 0; i = i - 4)
		uart_hex4((int)((v >> i) & 0xFu));
}

static void uart_dec(unsigned int u)
{
	unsigned int pw[10];
	int np = 0;
	unsigned int p = 1, hi;
	int d;

	while (1) {
		pw[np++] = p;
		hi = (p << 3) + (p << 1);
		if (hi > u || hi < p || np >= 10)
			break;
		p = hi;
	}
	while (np) {
		p = pw[--np];
		d = 0;
		while (u >= p) {
			u = u - p;
			d = d + 1;
		}
		uart_putc('0' + d);
	}
}

static void cyc_init(void)
{
	TMR_LOAD  = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL  = 1u;
}

/* 延时 n 拍（27MHz 下 n=27000000 约 1 秒）。带保险，计时器没跑也不会卡死。 */
static void delay_cycles(unsigned int n)
{
	unsigned int t0 = TMR_COUNT;
	unsigned int guard = 0;

	while ((t0 - TMR_COUNT) < n) {
		guard = guard + 1;
		if (guard == 0)		/* 绕一整圈还没到 = 计时器没在走 */
			break;
	}
}

/* 只把第 bit 位置 0/1，其余位按 base 保持不变；然后写出去 */
static unsigned int g_base = 0;

static void pin_set(int bit, int v)
{
	unsigned int m = 1u << bit;
	unsigned int o = GPIO_ODR;
	if (v)
		o = o | m;
	else
		o = o & ~m;
	GPIO_ODR = o;
}

int main(void)
{
	unsigned int c0, c1;
	int k, rep;

	UART_DIV = 233;			/* 27MHz / 115200 - 1 */

	uart_puts("\r\n\r\n=== pin_walk: 慢速引脚走访（用万用表认线）===\r\n");

	cyc_init();
	c0 = TMR_COUNT;
	delay_cycles(270000u);		/* ~10ms */
	c1 = TMR_COUNT;
	uart_puts("计时器自检: 270000 拍延时实测 = ");
	uart_dec(c0 - c1);
	uart_puts(" 拍\r\n");
	if ((c0 - c1) < 27000u || (c0 - c1) > 2700000u)
		uart_puts("⚠ 计时器读数可疑，下面的节拍可能不准（但引脚照样会翻）\r\n");

	/* 先把四根都释放（高），MOSI/MISO/SCK/CS 都不驱动 */
	GPIO_ODR = (1u << B_MISO) | (1u << B_MOSI) | (1u << B_SCK) | (1u << B_CS);
	g_base = GPIO_ODR;
	delay_cycles(2700000u);		/* 100ms */

	uart_puts("\r\n把万用表（直流电压档）表笔点在卡的触点上，看它跟着哪一段跳。\r\n");
	uart_puts("每根脚：高 0.7 秒 -> 低 0.7 秒，重复 4 次。\r\n\r\n");

	for (;;) {
		for (k = 0; k < 4; k = k + 1) {
			int bit;

			if (k == 0) { bit = B_CS;   uart_puts("[>>] 现在翻 CS   = FPGA pin 51 (gpio[5])  -> 应到卡触点 2 (DAT3)\r\n"); }
			if (k == 1) { bit = B_SCK;  uart_puts("[>>] 现在翻 SCK  = FPGA pin 48 (gpio[4])  -> 应到卡触点 5 (CLK)\r\n"); }
			if (k == 2) { bit = B_MOSI; uart_puts("[>>] 现在翻 MOSI = FPGA pin 55 (gpio[3])  -> 应到卡触点 3 (CMD)\r\n"); }
			if (k == 3) { bit = B_MISO; uart_puts("[>>] 现在翻 MISO = FPGA pin 49 (gpio[2])  -> 应到卡触点 7 (DAT0)\r\n"); }

			for (rep = 0; rep < 4; rep = rep + 1) {
				pin_set(bit, 1);
				delay_cycles(18900000u);	/* ~0.7 秒 */
				pin_set(bit, 0);
				delay_cycles(18900000u);
			}
			pin_set(bit, 1);
			uart_puts("     读完这一段了。\r\n");
			delay_cycles(5400000u);			/* 0.2 秒 */
		}
		uart_puts("\r\n--- 一轮走完，从头再来 ---\r\n\r\n");
	}

	return 0;
}
