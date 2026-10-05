/*=============================================================================
 * fat_read.c -- 从 TF 卡的 FAT32 里读一个文件打到串口
 *
 *   python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
 *       --prog devices/sd-spi/fat_read.c --no-run --no-verify
 *   用户串口 /dev/ttyUSB0 @115200（CH340），调试口 /dev/ttyUSB2（SIPEED if01）
 *
 * 现在它只是一层"壳"：真正的活都在两个库里
 * --------------------------------------------
 *   devices/soft-spi/soft_spi.h  软件 SPI 主机（GPIO 位翻转）
 *   devices/sd-spi/sd_spi.h      SD 卡 SPI 模式：命令帧、读块
 *   devices/sd-spi/fat32.h       FAT32 只读：挂载、找文件、跟簇链读
 *   devices/std-uart/uart.h      串口
 *
 * 之前这些全挤在这一个文件里（460 行），于是 bootloader 想复用就只能再抄一遍。
 * 拆开之后 bootloader 直接用同一份 sd_spi.h + fat32.h，这个程序退化成
 * "把库里发生的事打出来" —— 它的价值变成了**诊断台**：
 * 卡/接线/BPB 有任何异常，先跑它，每一步的原始值都在下面。
 *
 * 顺带，fat32.h 是可以脱离硬件单测的（它只依赖 sd_read_block 一个原语）：
 *   bash devices/sd-spi/test_fat32.sh
 *
 * 接线：板载 TF 卡槽 -> GPIO P1（完整映射见 sd_pins.h）
 *       P1[0]=pin83=SCK  P1[1]=pin82=MOSI  P1[2]=pin84=MISO  P1[3]=pin81=CS
 *       ⚠ SCK 必须上拉（准双向口写 1 = 高阻；卡槽 CLK 板上没有上拉，dbg.cst 里
 *         gpio1[0] 已 PULL_MODE=UP，其余几根靠板上 10K）
 *===========================================================================*/

#define SOSPI_DLY      0

#include "sd_pins.h"			/* 引脚/寄存器映射，必须在 soft_spi.h 之前 */
#include "../soft-spi/soft_spi.h"
#include "../std-uart/uart.h"
#include "sd_spi.h"
#include "fat32.h"

/* 要读的文件。名字写成 "README.TXT" 这样就行，库内部会补空格、转大写。 */
#define WANT_FILE "README.TXT"

static void dump_prefix(unsigned char *p, int n)
{
	int i;
	for (i = 0; i < n; i = i + 1) {
		uart_hex((unsigned int)p[i], 2);
		uart_putc(' ');
	}
}

/* ---- 卡：初始化 + 库看到的每一步原始值 ---- */
static int card_up(void)
{
	uart_puts("[card] SPI 引脚 MISO=P1[2]/pin84 MOSI=P1[1]/pin82 SCK=P1[0]/pin83 CS=P1[3]/pin81\r\n");

	if (!sd_init()) {
		uart_puts("[card] !! 初始化失败\r\n");
		uart_puts("       CMD0  R1=0x"); uart_hex(sd_t_cmd0_r1, 2);
		uart_puts("（期望 0x01 = 进 SPI 模式；0xff = 卡没应答，查线/上拉/供电）\r\n");
		uart_puts("       CMD8  R1=0x"); uart_hex(sd_t_cmd8_r1, 2);
		uart_puts("  ACMD41 轮数="); uart_dec(sd_t_acmd41_loops);
		uart_puts(" R1=0x"); uart_hex(sd_t_cmd58_r1, 2);
		uart_puts("\r\n       ⚠ 若 CMD0 回 0x09 就是 CRC 错（本程序用真 CRC7，一般不会）\r\n");
		return 0;
	}
	uart_puts("[card] CMD0 R1=0x"); uart_hex(sd_t_cmd0_r1, 2);
	uart_puts("  CMD8 R1=0x"); uart_hex(sd_t_cmd8_r1, 2);
	uart_puts(" R7=");
	dump_prefix(sd_t_cmd8_r7, 4);
	uart_puts("  ACMD41 轮数="); uart_dec(sd_t_acmd41_loops);
	uart_puts("\r\n[card] CMD58 OCR="); uart_hex(sd_t_ocr, 8);
	uart_puts(sd_ccs ? "  CCS=1 块寻址\r\n" : "  CCS=0 字节寻址\r\n");
	return 1;
}

int main(void)
{
	unsigned int got = 0, n, first = 0, size = 0;
	unsigned char buf[512];
	unsigned char *e;
	int shown = 0;

	uart_init();

	uart_puts("\r\n\r\n=== fat_read: 从 TF 卡 FAT32 里读一个文件 ===\r\n");

	if (!card_up())
		goto done;

	/* ---- 挂载 ---- */
	if (!fat32_mount()) {
		uart_puts("[bpb ] !! 挂载失败：没在 LBA 0 / 分区表 / 2048 找到能认的 FAT32 引导扇区\r\n");
		goto done;
	}
	uart_puts("[bpb ] 卷在块 "); uart_dec(fs_vol);
	uart_puts("（");
	uart_puts(fs_how == 0u ? "LBA0 本身就是引导扇区"
	         : fs_how == 1u ? "来自 MBR 分区表"
	         : "MBR 分区表是空的，按惯例兜底到 2048");
	uart_puts("）\r\n");
	uart_puts("[bpb ] 簇="); uart_dec(fs_club);
	uart_puts(" 字节  FAT="); uart_dec(fs_nfat);
	uart_puts(" 份 x "); uart_dec(fs_fatsz);
	uart_puts(" 扇区  根簇="); uart_dec(fs_rootclu);
	uart_puts("\r\n      FAT#1@"); uart_dec(fs_fat1);
	uart_puts("  数据区@"); uart_dec(fs_data);
	uart_puts("  HiddSec="); uart_dec(fs_hidd);
	uart_puts("\r\n");

	/* ---- 列一遍根目录 ----
	 * 这一步不是装饰：**"文件明明拷进卡里了，为什么找不到"** 十次有九次
	 * 是短名不对（比如卡上叫 MAIN.EXE 而程序找的是 MAIN.BIN，或者工具
	 * 写成了长文件名 MAIN.EXE.TXT）。把目录项原样打出来，一眼就能看出来。 */
	uart_puts("[root] 根目录（短名 / 属性 / 首簇 / 大小）:\r\n");
	fat32_root_reset();
	while (fat32_root_next(&e)) {
		char nm[16];
		unsigned int attr = fs8(e, 11u);

		fat32_ent_name(e, nm);
		uart_puts("       ");
		uart_puts(nm);
		if ((attr & 0x3Fu) == 0x0Fu) {
			uart_puts("\r\n");
			continue;		/* 长文件名项没有首簇/大小 */
		}
		uart_puts("  attr=0x"); uart_hex(attr, 2);
		uart_puts("  首簇="); uart_dec((fs16(e, 20u) << 16) | fs16(e, 26u));
		uart_puts("  大小="); uart_dec(fs32(e, 28u));
		uart_puts("\r\n");
	}

	/* ---- 找文件 ---- */
	if (!fat32_open(WANT_FILE)) {
		uart_puts("[root] !! 根目录里没有 " WANT_FILE "\r\n");
		goto done;
	}
	first = fs_ofirst;
	size  = fat32_size();
	uart_puts("[root] 命中 " WANT_FILE "：首簇="); uart_dec(first);
	uart_puts(" 大小="); uart_dec(size);
	uart_puts(" 字节\r\n");

	/* ---- 逐块读出来打串口 ---- */
	uart_puts("[file] 内容:\r\n----8<----\r\n");
	while ((n = fat32_read(buf, sizeof buf)) > 0) {
		unsigned int i;
		for (i = 0; i < n; i = i + 1)
			uart_putc((int)buf[i]);
		got = got + n;
		shown = 1;
	}
	if (shown)
		uart_putc('\r');
	uart_puts("---->8----\r\n");
	uart_puts("[file] 共 "); uart_dec(got);
	uart_puts(" 字节");
	if (got != size) {
		uart_puts("  !! 和目录项报的 "); uart_dec(size);
		uart_puts(" 不一致（簇链/寻址有问题）");
	}
	uart_puts("\r\n");

done:
	uart_puts("=== done ===\r\n");
	for (;;) {
	}
	return 0;
}
