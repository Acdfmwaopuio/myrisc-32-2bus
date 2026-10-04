/*=============================================================================
 * sd_min.c -- 软 SPI 探 TF 卡（精简版）
 *
 *   大探针 sd_probe.c 堆到 14KB（离 block0 的 16KB 只剩 2.3KB 栈）后行为异常，
 *   这一版**只留必需的**：初始化 -> CMD0 -> CMD8 -> ACMD41 -> CMD58 ->
 *   CMD17 读两个扇区。没有自检、没有回环、没有降速扫描。
 *
 *   接线（本板引脚号 -> gpio 位号）：
 *       pin 49 = gpio[2] = MISO   <- 卡 DAT0
 *       pin 55 = gpio[3] = MOSI   -> 卡 CMD
 *       pin 48 = gpio[4] = SCK    -> 卡 CLK
 *       pin 51 = gpio[5] = CS     -> 卡 DAT3
 *===========================================================================*/

#define SOSPI_MISO_BIT 2	/* pin 49 */
#define SOSPI_MOSI_BIT 3	/* pin 55 */
#define SOSPI_SCK_BIT  4	/* pin 48 */
#define SOSPI_CS_BIT   5	/* pin 51 */
#define SOSPI_DLY      0

#include "../soft-spi/soft_spi.h"

#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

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

static unsigned char blk[512];

/* SD 命令的 CRC7（多项式 x^7+x^3+1 = 0x09），覆盖 cmd 字节 + 4 个 arg 字节。
 * 返回的就是命令帧第 6 个字节（crc7<<1 | 1）。 */
static unsigned int sdcrc7(unsigned int *b, int n)
{
	unsigned int crc = 0;
	int k, i;

	for (k = 0; k < n; k = k + 1) {
		unsigned int v = b[k] & 0xFFu;
		for (i = 7; i >= 0; i = i - 1) {
			unsigned int inb = (v >> i) & 1u;
			unsigned int t = ((crc >> 6) & 1u) ^ inb;
			crc = (crc << 1) & 0x7Fu;
			if (t)
				crc = crc ^ 0x09u;
		}
	}
	return (crc << 1) | 1u;
}

/* 发命令帧，返回 R1 */
static unsigned int cmd_frame(unsigned int cmd, unsigned int addr, unsigned int crc)
{
	unsigned int r1;
	int i;

	sospi_xfer(0xFFu);
	{
		unsigned int fb[5];
		fb[0] = 0x40u | (cmd & 0x3Fu);
		fb[1] = (addr >> 24) & 0xFFu;
		fb[2] = (addr >> 16) & 0xFFu;
		fb[3] = (addr >>  8) & 0xFFu;
		fb[4] =  addr        & 0xFFu;
		sospi_xfer(fb[0]);
		sospi_xfer(fb[1]);
		sospi_xfer(fb[2]);
		sospi_xfer(fb[3]);
		sospi_xfer(fb[4]);
		crc = sdcrc7(fb, 5);	/* 用真 CRC，不再发 0xff */
	}
	sospi_xfer(crc & 0xFFu);
	r1 = 0xFFu;
	for (i = 0; i < 16; i = i + 1) {
		r1 = sospi_xfer(0xFFu);
		if ((r1 & 0x80u) == 0)
			break;
	}
	return r1;
}

static int read_block(unsigned int lba, unsigned char *buf)
{
	unsigned int r1, tok;
	int i;

	sospi_begin();
	r1 = cmd_frame(17u, lba, 0xFFu);
	if (r1 != 0x00u) {
		sospi_end();
		return 0;
	}
	tok = 0xFFu;
	for (i = 0; i < 200000; i = i + 1) {
		tok = sospi_xfer(0xFFu);
		if (tok != 0xFFu)
			break;
	}
	if (tok != 0xFEu) {
		sospi_end();
		return 0;
	}
	sospi_recv(buf, 512);
	sospi_xfer(0xFFu);
	sospi_xfer(0xFFu);
	sospi_end();
	return 1;
}

/* 发命令并原样 dump 16 个响应字节 —— 看对齐对不对 */
static void cmd_raw(unsigned int cmd, unsigned int addr)
{
	unsigned int fb[5], v;
	int i;

	fb[0] = 0x40u | (cmd & 0x3Fu);
	fb[1] = (addr >> 24) & 0xFFu;
	fb[2] = (addr >> 16) & 0xFFu;
	fb[3] = (addr >>  8) & 0xFFu;
	fb[4] =  addr        & 0xFFu;
	sospi_xfer(0xFFu);
	for (i = 0; i < 5; i = i + 1)
		sospi_xfer(fb[i]);
	sospi_xfer(sdcrc7(fb, 5));
	for (i = 0; i < 16; i = i + 1) {
		v = sospi_xfer(0xFFu) & 0xFFu;
		uart_hex(v, 2);
		uart_putc(' ');
	}
	uart_puts("\r\n");
}

int main(void)
{
	unsigned int r1, i;
	unsigned char ex[4];

	UART_DIV = 233;
	uart_puts("\r\n\r\n=== sd_min: 软 SPI 探卡（精简版）===\r\n");

	sospi_init();

	/* 降速：dly=20 大约把 SPI 从 ~150kHz 降到 ~10kHz。
	 * 用来判断"R7 首字节 f0 / LBA0 尾巴 0300"这种个别位错，是不是采样点/速度问题。*/
	sospi_set_dly(20u);

	/* ⚠ 必须先把 CS 拉低！CMD0 是"CMD0 期间 CS 低"才让卡进 SPI 模式的那一下。
	 *   第一版这里忘了 sospi_begin()，等于在 CS 高的时候发命令 —— 卡根本不看。 */
	uart_puts("[CMD0 ] ");
	sospi_begin();
	r1 = cmd_frame(0u, 0x00000000u, 0x95u);
	uart_puts("R1=0x"); uart_hex(r1, 2);
	if (r1 == 0x01u) uart_puts("  OK 进 SPI 模式");
	uart_puts("\r\n");

	/* 再发一次 CMD0，把**原始** 16 个响应字节打出来：看 MISO 到底是"一直 0"
	 * 还是"真在回一个响应"。这一步能直接分清"读时序错了"和"线是死的"。 */
	uart_puts("[CMD0 raw] ");
	{
		unsigned int v;
		sospi_xfer(0xFFu);
		sospi_xfer(0x40u); sospi_xfer(0x00u); sospi_xfer(0x00u);
		sospi_xfer(0x00u); sospi_xfer(0x00u); sospi_xfer(0x95u);
		for (i = 0; i < 16; i = i + 1) {
			v = sospi_xfer(0xFFu) & 0xFFu;
			uart_hex(v, 2);
			uart_putc(' ');
		}
	}
	sospi_end();
	uart_puts("\r\n");

	uart_puts("[CMD8 ] ");
	sospi_begin();
	r1 = cmd_frame(8u, 0x000001AAu, 0x87u);
	uart_puts("R1=0x"); uart_hex(r1, 2);
	if ((r1 & 0x80u) == 0u) {
		sospi_recv(ex, 4);
		uart_puts(" R7=");
		for (i = 0; i < 4; i = i + 1) { uart_hex((unsigned int)ex[i], 2); uart_puts(" "); }
	}
	sospi_end();
	uart_puts("\r\n");

	uart_puts("[CMD8 raw] ");
	sospi_begin(); cmd_raw(8u, 0x000001AAu); sospi_end();

	uart_puts("[ACMD41] ");
	for (i = 0; i < 64; i = i + 1) {
		sospi_begin();
		r1 = cmd_frame(55u, 0u, 0xFFu);
		if (r1 <= 0x01u)
			r1 = cmd_frame(41u, 0x40100000u, 0xFFu);
		sospi_end();
		if (r1 == 0x00u)
			break;
	}
	uart_puts("轮数="); uart_dec(i);
	uart_puts(" R1=0x"); uart_hex(r1, 2);
	uart_puts("\r\n");

	uart_puts("[ACMD41 raw] ");
	sospi_begin(); cmd_raw(55u, 0u); cmd_raw(41u, 0x40100000u); sospi_end();

	uart_puts("[CMD58] ");
	sospi_begin();
	r1 = cmd_frame(58u, 0u, 0xFFu);
	uart_puts("R1=0x"); uart_hex(r1, 2);
	if ((r1 & 0x80u) == 0u) {
		unsigned int ocr;
		sospi_recv(ex, 4);
		ocr = ((unsigned int)ex[0] << 24) | ((unsigned int)ex[1] << 16)
		    | ((unsigned int)ex[2] <<  8) | (unsigned int)ex[3];
		uart_puts(" OCR=");
		for (i = 0; i < 4; i = i + 1) uart_hex((unsigned int)ex[i], 2);
		uart_puts((ocr & 0x40000000u) ? "  CCS=1 块寻址" : "  CCS=0 字节寻址");
	}
	sospi_end();
	uart_puts("\r\n");

	uart_puts("[CMD58 raw] ");
	sospi_begin(); cmd_raw(58u, 0u); sospi_end();

	uart_puts("[LBA0 ] ");
	if (read_block(0u, blk)) {
		uart_puts("ok 前16字节=");
		for (i = 0; i < 16; i = i + 1) uart_hex((unsigned int)blk[i], 2);
		uart_puts(" sig=");
		uart_hex((unsigned int)blk[510], 2);
		uart_hex((unsigned int)blk[511], 2);
	} else {
		uart_puts("FAIL");
	}
	uart_puts("\r\n");

	uart_puts("[LBA2048] ");
	if (read_block(2048u, blk)) {
		uart_puts("ok 前16字节=");
		for (i = 0; i < 16; i = i + 1) uart_hex((unsigned int)blk[i], 2);
		uart_puts(" FS=");
		for (i = 0x52; i < 0x5Au; i = i + 1) {
			if (blk[i] >= 32 && blk[i] < 127)
				uart_putc((int)blk[i]);
			else
				uart_putc('.');
		}
	} else {
		uart_puts("FAIL");
	}
	uart_puts("\r\n");

	uart_puts("=== done ===\r\n");
	while (1) {
	}
	return 0;
}
