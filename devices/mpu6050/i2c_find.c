
#define SI2C_DLY 8
#include "../soft-i2c/soft_i2c.h"

#include "../std-uart/uart.h"

/* 扫一对引脚：返回命中的地址个数；电气上不成立（有脚没上拉）返回 -1。 */
static int scan_pair(int scl, int sda)
{
	int a, n = 0;

	/* 先把 8 根脚**全部**释放：上一对扫完可能把别的脚留在拉低状态，
	 * 而真器件正好挂在其中某根上的话，会被再次拽住（甚至卡在半事务里）。 */
	SI2C_GPIO_ODR = 0xFF;
	si2c_config(scl, sda, SI2C_DLY);
	si2c_init();
	if (!si2c_lines_ok())
		return -1;		/* 悬空脚会被误判成 ACK，直接跳过 */
	/* 把"真正扫了哪些对"打出来：被跳过的对不算，好让你知道结果覆盖了谁 */
	uart_puts("  scan scl=gpio["); uart_dec_signed(scl); uart_puts("] sda=gpio["); uart_dec_signed(sda); uart_puts("]\r\n");
	for (a = 0x08; a < 0x78; a = a + 1) {
		if (si2c_probe((unsigned char)a)) {
			uart_puts("  FOUND scl=gpio["); uart_dec_signed(scl);
			uart_puts("] sda=gpio["); uart_dec_signed(sda);
			uart_puts("] addr=0x"); uart_hex((unsigned int)a, 2);
			uart_puts("\r\n");
			n = n + 1;
		}
	}
	return n;
}

static void show_idle(void)
{
	int i;
	uart_puts("idle (ODR=FF) IDR per pin:\r\n");
	for (i = 0; i < 8; i = i + 1) {
		uart_puts("  gpio["); uart_dec_signed(i); uart_puts("] = ");
		uart_dec_signed((int)((SI2C_GPIO_IDR >> i) & 1u));
		uart_puts("\r\n");
	}
}

void main(void)
{
	int i, j, n = 0, skipped = 0, r;

	uart_init();
	SI2C_GPIO_ODR = 0xFF;		/* 8 根脚全部释放 */

	uart_puts("\r\n=== I2C pin finder（用 soft_i2c 库）===\r\n");
	show_idle();

	uart_puts("scanning pin pairs with both lines pulled up, addr 0x08..0x77 ...\r\n");
	for (i = 0; i < 8; i = i + 1) {
		for (j = 0; j < 8; j = j + 1) {
			if (i == j)
				continue;
			r = scan_pair(i, j);
			if (r < 0)
				skipped = skipped + 1;
			else
				n = n + r;
		}
	}
	if (n == 0)
		uart_puts("  (no device on any usable pin pair)\r\n");
	uart_puts("done, hits = "); uart_dec_signed(n);
	uart_puts(", skipped pairs = "); uart_dec_signed(skipped);
	uart_puts("\r\n");

	SI2C_GPIO_ODR = 0xFF;
	for (;;) {
	}
}
