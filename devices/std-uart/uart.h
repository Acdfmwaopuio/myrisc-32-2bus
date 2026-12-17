
#ifndef MYRISC32_UART_H
#define MYRISC32_UART_H

/* 寄存器 */
#define UART_DATA (*(volatile unsigned int *)(-0xC00))	/* 0xFFFF_F400 */
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))	/* 0xFFFF_F404 */
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))	/* 0xFFFF_F408 */
#define UART_TXREM (*(volatile unsigned int *)(-0xBF4))	/* 0xFFFF_F40C 只读 */
#define UART_RXREM (*(volatile unsigned int *)(-0xBF0))	/* 0xFFFF_F410 只读 */
#define UART_FICAP (*(volatile unsigned int *)(-0xBEC))	/* 0xFFFF_F414 只读 */
#define UART_TXWMK (*(volatile unsigned int *)(-0xBE8))	/* 0xFFFF_F418 TX 中断水位 */
#define UART_RXWMK (*(volatile unsigned int *)(-0xBE4))	/* 0xFFFF_F41C RX 中断水位 */

/* FIFO 可用容量。⚠ 2047 不是笔误：满判据浪费 1 格，真实可用量就是 2047，
 *   硬件侧 +0x14 FICAP 读出来的也是这个值。 */
#define UART_FIFO_CAP 2047u

/* STAT 位 */
#define UART_TX_READY 1u	/* bit0：TX FIFO 未满，可以写 DATA */
#define UART_RX_REQ   2u	/* bit1：RX FIFO 非空 */
#define UART_TX_BUSY  4u	/* bit2：正在发一帧（FIFO 里可能还有排队的） */
#define UART_RX_FULL  8u	/* bit3：RX FIFO 满 */
#define UART_RX_EMPTY 16u	/* bit4：RX FIFO 空 */
#define UART_TX_WMK 64u		/* bit6：TX 水位命中（剩余可写 >= TXWMK；默认=排空） */
#define UART_RX_WMK 128u	/* bit7：RX 水位命中（已收 >= RXWMK；默认=收满） */
#define UART_TX_EMPTY 32u	/* bit5：TX FIFO 空 **且** 发送器空闲 = 全部发完。
				   和 tx_ready 不同：发送过程中 tx_ready 仍是 1，
				   本位要等最后一个字节的停止位发完才置 1。 */

static unsigned int uart_tx_remain(void)
{
	return UART_TXREM & 0x7FFu;
}

static unsigned int uart_rx_remain(void)
{
	return UART_RXREM & 0x7FFu;
}

/* 本板 27MHz 直连下的 115200。换时钟/波特率就覆盖它。 */
#ifndef UART_DIV_DEFAULT
#define UART_DIV_DEFAULT 233u
#endif

/* 配置 */


#ifndef UART_NO_TX

/* 写 DIV。**每个用串口的程序都要调**（复位值 116 是按 13.5MHz 算的）。 */
static void uart_init(void)
{
	UART_DIV = UART_DIV_DEFAULT;
}

/* 运行期改波特率。⚠ 只在空闲时改。 */
static void uart_set_div(unsigned int div)
{
	UART_DIV = div;
}

/* 发送 */

static void uart_putc(int c)
{
	while ((UART_STAT & UART_TX_READY) == 0) {
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void uart_puts(const char *s)
{
	while (*s)
		uart_putc((int)*s++);
}

/* 半字节（0-f），小写 */
static void uart_hex4(unsigned int d)
{
	d = d & 0xFu;
	if (d < 10u) uart_putc('0' + (int)d);
	else         uart_putc('a' + (int)d - 10);
}

/* 定宽十六进制，digits 个半字节（不足补前导 0）。uart_hex(0xDEAD, 4) = "dead" */
static void uart_hex(unsigned int v, int digits)
{
	int i;
	for (i = (digits << 2) - 4; i >= 0; i = i - 4)
		uart_hex4((v >> i) & 0xFu);
}

static void uart_dec(unsigned int u)
{
	unsigned int pw[10];
	int np = 0;
	unsigned int p = 1, hi;
	int d;

	while (1) {
		pw[np++] = p;
		hi = (p << 3) + (p << 1);	/* p * 10，不用乘法 */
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

static void uart_dec_signed(int v)
{
	if (v < 0) {
		uart_putc('-');
		uart_dec(~(unsigned int)v + 1u);	/* 取反加一 = 取绝对值 */
	} else {
		uart_dec((unsigned int)v);
	}
}

/* `xx xx xx ...`（小写、空格分隔），排查"读回来的是什么"时最常用的一行。 */
static void uart_hexbuf(const unsigned char *p, int n)
{
	int i;
	for (i = 0; i < n; i = i + 1) {
		uart_hex((unsigned int)p[i], 2);
		if (i + 1 < n)
			uart_putc(' ');
	}
}

#else /* UART_NO_TX：TX 侧全部空操作，见上面的说明 */

static void uart_init(void) { }
static void uart_set_div(unsigned int div) { }
static void uart_putc(int c) { }
static void uart_puts(const char *s) { }
static void uart_hex4(unsigned int d) { }
static void uart_hex(unsigned int v, int digits) { }
static void uart_dec(unsigned int u) { }
static void uart_dec_signed(int v) { }
static void uart_hexbuf(const unsigned char *p, int n) { }

#endif /* UART_NO_TX */

#ifndef UART_NO_RX

/* FIFO 里有数据吗 */
static int uart_rx_ready(void)
{
	return (UART_STAT & UART_RX_REQ) != 0;
}

/* 取一个字节；**没有数据返回 -1**（不阻塞）。 */
static int uart_getc(void)
{
	if ((UART_STAT & UART_RX_REQ) != 0)
		return (int)(UART_DATA & 0xFFu);
	return -1;
}

/* 阻塞取一个字节（0..255）。FIFO 空就一直等。 */
static int uart_getc_wait(void)
{
	int c;
	while ((c = uart_getc()) < 0) {
	}
	return c;
}

#endif /* UART_NO_RX */

#endif /* MYRISC32_UART_H */
