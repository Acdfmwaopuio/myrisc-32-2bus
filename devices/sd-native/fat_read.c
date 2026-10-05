/*=============================================================================
 * fat_read.c -- 4-bit SD 原生模式 + FAT32：读一个文件打到串口
 *
 *   cd tops/dbg
 *   python3 dbg_host.py --port /dev/ttyUSB1 \
 *       --prog devices/sd-native/fat_read.c --no-run --no-verify
 *   用户串口（CH340）@115200 看输出
 *
 * 它和 devices/sd-spi/fat_read.c 是**同一件事的两种协议**，差别只有一处：
 *   sd_spi.h  ->  sd_native.h
 * 上面那层 fat32.h 一行都没改 —— 这就是"接口对齐、可 drop-in 替换"这个
 * 设计目标的实测证据（fat32.h 只要求一个 sd_read_block(blk, buf)）。
 *
 * ⚠ 跑之前卡必须**刚拔插过**：SPI 模式是单向门，卡一旦在 CS 拉低时收过 CMD0
 *   就不再理 SD 模式的命令（见 sd_native.h 顶部那段）。
 *   别和 devices/sd-spi/ 下的任何程序交替跑，否则每次都要再拔插一次。
 *===========================================================================*/

#define FAT32_NO_ROOTLIST 1		/* 不要根目录遍历，省 block0 空间 */
#define UART_NO_RX 1			/* 只发不收 */

#include "sd_native.h"
#include "../std-uart/uart.h"
#include "../sd-spi/fat32.h"		/* 只依赖 sd_read_block() */

#define WANT_FILE "README.TXT"

int main(void)
{
	unsigned char buf[512];
	unsigned int n, size, got, i;

	uart_init();
	uart_puts("\r\n\r\n=== sd-native fat_read: 4-bit SD + FAT32 ===\r\n");
	uart_puts("引脚 P1: CLK=pin83 CMD=pin82 D0=pin84 D3=pin81 D1=pin85 D2=pin80\r\n");

	/* ---- 卡：SD 原生模式 ---- */
	if (!sd_init()) {
		uart_puts("!! SD 原生模式初始化失败（走到第 ");
		uart_dec(sd_t_step);
		uart_puts(" 步，逐步日志: ");
		for (i = 1; i <= 10u; i = i + 1) {
			uart_dec((unsigned int)sd_t_log[i]);
			uart_puts(" ");
		}
		uart_puts("）\r\n   ⚠ 先确认卡刚拔插过（SPI 模式是单向门）。\r\n");
		for (;;) {
		}
	}
	uart_puts("[card] SD 原生模式 OK  OCR=0x"); uart_hex(sd_t_ocr, 8);
	uart_puts(sd_ccs ? " CCS=1 块寻址" : " CCS=0 字节寻址");
	uart_puts("  RCA=0x"); uart_hex(sd_t_rca, 4);
	uart_puts("  总线=4bit\r\n");

	/* ---- 文件系统 ---- */
	if (!fat32_mount()) {
		uart_puts("!! FAT32 挂载失败\r\n");
		for (;;) {
		}
	}
	uart_puts("[bpb ] 卷@"); uart_dec(fs_vol);
	uart_puts("  簇="); uart_dec(fs_club);
	uart_puts("B  FAT="); uart_dec(fs_nfat);
	uart_puts("x"); uart_dec(fs_fatsz);
	uart_puts(" 扇区  根簇="); uart_dec(fs_rootclu);
	uart_puts("  数据区@"); uart_dec(fs_data);
	uart_puts("\r\n");

	if (!fat32_open(WANT_FILE)) {
		uart_puts("!! 根目录里没有 " WANT_FILE "\r\n");
		for (;;) {
		}
	}
	size = fat32_size();
	uart_puts("[file] " WANT_FILE " 大小="); uart_dec(size);
	uart_puts(" 字节\r\n----8<----\r\n");

	got = 0;
	while (got < size && (n = fat32_read(buf, sizeof buf)) > 0) {
		for (i = 0; i < n && got < size; i = i + 1) {
			uart_putc((int)buf[i]);
			got = got + 1;
		}
	}
	uart_puts("\r\n---->8----\r\n[file] 读到 "); uart_dec(got);
	uart_puts(" 字节");
	uart_puts(got == size ? "  OK 和目录项报的一致\r\n"
			      : "  ⚠ 和目录项对不上\r\n");
	uart_puts("=== done ===\r\n");
	for (;;) {
	}
	return 0;
}
