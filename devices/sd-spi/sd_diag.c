/*=============================================================================
 * sd_diag.c -- 分离实验：MISO 为什么在"发命令"时变 0
 *
 *   sd_min 观察到的怪事：
 *     [1c]（CS 低，只灌 0xff，不发命令）-> MISO ≈ 0xff
 *     发 CMD0                          -> MISO 全 0x00
 *   这一版把变量拆开：
 *     [A] CS 高（卡没被选中）+ 发 CMD0   -> 若还是 0，就不是卡在驱动
 *     [B] CS 低 + 全速      + 发 CMD0
 *     [C] CS 低 + dly=200   + 发 CMD0   -> 变好 = 时序问题
 *     [D] CS 低 + dly=2000  + 发 CMD0
 *     [E] CS 低 + 全速      + 不发命令，只灌 0xff
 *     [F] CS 低 + 全速      + 只发一个字节 0x40
 *===========================================================================*/

#define SOSPI_MISO_BIT 2
#define SOSPI_MOSI_BIT 3
#define SOSPI_SCK_BIT  4
#define SOSPI_CS_BIT   5
#define SOSPI_DLY      0

#include "../soft-spi/soft_spi.h"
#include "../std-uart/uart.h"

/* 读 16 个字节并原样打出来 */
static void dump16(void)
{
	unsigned int v;
	int i;

	for (i = 0; i < 16; i = i + 1) {
		v = sospi_xfer(0xFFu) & 0xFFu;
		uart_hex(v, 2);
		uart_putc(' ');
	}
	uart_puts("\r\n");
}

/* 发一次 CMD0（0x40 00 00 00 00 95），不带 CS 控制 */
static void send_cmd0(void)
{
	sospi_xfer(0xFFu);
	sospi_xfer(0x40u);
	sospi_xfer(0x00u);
	sospi_xfer(0x00u);
	sospi_xfer(0x00u);
	sospi_xfer(0x00u);
	sospi_xfer(0x95u);
}

int main(void)
{
	uart_init();
	uart_puts("\r\n\r\n=== sd_diag: MISO 分离实验 ===\r\n");

	sospi_init();

	uart_puts("[A] CS 高 + CMD0     : ");
	sospi_end();
	dump16();

	uart_puts("[B] CS 低 全速 + CMD0: ");
	sospi_begin();
	send_cmd0();
	dump16();
	sospi_end();

	uart_puts("[C] CS 低 dly=200   : ");
	sospi_set_dly(200u);
	sospi_begin();
	send_cmd0();
	dump16();
	sospi_end();

	uart_puts("[D] CS 低 dly=2000  : ");
	sospi_set_dly(2000u);
	sospi_begin();
	send_cmd0();
	dump16();
	sospi_end();

	sospi_set_dly(0u);

	uart_puts("[E] CS 低 全速 无命令: ");
	sospi_begin();
	dump16();
	sospi_end();

	uart_puts("[F] CS 低 全速 只发1字节: ");
	sospi_begin();
	sospi_xfer(0x40u);
	dump16();
	sospi_end();

	uart_puts("[G] CS 低 全速 只发0xff: ");
	sospi_begin();
	sospi_xfer(0xFFu);
	dump16();
	sospi_end();

	uart_puts("=== done ===\r\n");
	while (1) {
	}
	return 0;
}
