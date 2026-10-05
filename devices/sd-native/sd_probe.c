/*=============================================================================
 * sd_probe.c -- SD **原生模式**（4-bit）探针：初始化 + 读块 + 量吞吐
 *
 *   cd tops/dbg
 *   python3 dbg_host.py --port /dev/ttyUSB1 --prog devices/sd-native/sd_probe.c \
 *       --no-run --no-verify
 *   然后看用户串口（CH340）@115200
 *
 * 它比 sd-spi/sd_probe.c 小得多：那支是 SPI 模式的"全科诊断"，这一支只够
 * 回答"原生模式这条路通没通、快多少"。每走一步打一行，卡住时能直接看出是
 * 卡在哪一步。
 *===========================================================================*/

#include "sd_native.h"
#include "../std-uart/uart.h"

#define TMR_CTRL  (*(volatile unsigned int *)(-0x1400))
#define TMR_LOAD  (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT (*(volatile unsigned int *)(-0x13F8))

static unsigned char blk[512];

static unsigned int g_ticks;
static unsigned int g_blocks;

/*----------------------------------------------------------------------------
 * 诊断：SD 模式初始化失败时，用 **SPI 模式**敲一下卡，确认它还在不在。
 *
 * 为什么需要这一步：SD 卡一旦在 CS(DAT3) 拉低时收到过 CMD0，就**进入 SPI 模式
 * 并一直待在里面，直到断电（POR）** —— 之后 DAT3 拉高它就完全不搭理任何命令，
 * 表现出来正是"CMD8 无响应、ACMD41 转满都不回"。所以要先分清是
 *   (a) 卡被之前的 SPI 程序卡在 SPI 模式了（拔插一次卡就好），还是
 *   (b) 这个原生模式驱动本身有 bug。
 *
 * ⚠ 这个函数会把卡按进 SPI 模式，所以**只能在失败路径上调**，成功路径上
 *    碰都不能碰。
 *--------------------------------------------------------------------------*/
#ifdef SD_PROBE_SPI_DIAG
static unsigned int diag_odr;

static void diag_spi_byte(unsigned int v)
{
	int i;

	for (i = 7; i >= 0; i = i - 1) {
		if ((v >> i) & 1u)
			diag_odr = diag_odr | SD_CMD_M;
		else
			diag_odr = diag_odr & ~SD_CMD_M;
		SDN_ODR = diag_odr;
		SDN_ODR = diag_odr | SD_CLK_M;
		SDN_ODR = diag_odr;
	}
}

static unsigned int diag_spi_rx_bit(void)
{
	unsigned int v;

	SDN_ODR = diag_odr | SD_CLK_M;
	v = SDN_IDR;
	SDN_ODR = diag_odr & ~SD_CLK_M;
	return (v >> SD_D0_BIT) & 1u;	/* SPI 模式下 MISO = DAT0 */
}

/* 返回 SPI 模式的 R1（0x01 = idle，说明卡活着且在 SPI 模式）；0xFF = 没动静 */
static unsigned int diag_spi_alive(void)
{
	unsigned int i, k, r1;

	/* CS = DAT3 拉低；⚠ 必须把 CLK 也置 0 —— diag_spi_byte 靠"写 diag_odr
	 * (CLK 低) -> 写 diag_odr|CLK -> 写 diag_odr"产生时钟，diag_odr 里 CLK 是 1
	 * 的话三次写全是高，一个时钟都没有（这个坑踩过一次）。 */
	diag_odr = SD_ODR_REL & ~SD_D3_M & ~SD_CLK_M;
	SDN_ODR = diag_odr;

	/* CMD0 帧（0x40, arg=0, CRC 0x95），走 CMD 线（SPI 的 MOSI） */
	diag_spi_byte(0x40u);
	diag_spi_byte(0x00u);
	diag_spi_byte(0x00u);
	diag_spi_byte(0x00u);
	diag_spi_byte(0x00u);
	diag_spi_byte(0x95u);

	diag_odr = diag_odr | SD_CMD_M;		/* 释放 CMD，等 R1 */
	SDN_ODR = diag_odr;

	r1 = 0xFFu;
	for (k = 0; k < 16u; k = k + 1) {
		if (diag_spi_rx_bit() == 0u) {	/* 起始位 = R1 的 bit7（恒 0） */
			r1 = 0u;
			/* ⚠ 起始位已经吃掉，这里只再读 7 位 —— 多读一位会把结果
			 * 变成 R1<<1（踩过：0x01 被印成 0x03）。 */
			for (i = 0; i < 7u; i = i + 1)
				r1 = (r1 << 1) | diag_spi_rx_bit();
			break;
		}
	}
	return r1;
}
#endif /* SD_PROBE_SPI_DIAG */

static void dump(const unsigned char *p, unsigned int n)
{
	unsigned int i;

	for (i = 0; i < n; i = i + 1) {
		uart_hex((unsigned int)p[i], 2);
		uart_puts((i & 15u) == 15u ? "\r\n" : " ");
	}
}

int main(void)
{
	unsigned int i, m, t0;

	uart_init();
	uart_puts("\r\n\r\n=== sd_probe: SD 原生模式 / 4-bit ===\r\n");
	uart_puts("引脚 P1: CLK=pin83 CMD=pin82 D0=pin84 D3=pin81 D1=pin85 D2=pin80\r\n");

	/* ---- [0] 线电平自检：全释放后读回，应该全是 1（六根都有上拉）---- */
	SDN_ODR = SD_ODR_REL;
	for (i = 0; i < 400u; i = i + 1) {
	}
	m = SDN_IDR;
	uart_puts("[0] 全释放后 P1 IDR=0x");
	uart_hex(m & 0xFFu, 2);
	uart_puts("   DAT0-3=");
	uart_hex((m & SD_DAT_M) >> 2, 1);
	uart_puts("（六根都该是 1；DAT 哪根是 0 -> 那根没上拉或被卡拽住）\r\n");
	if ((m & 0x3Fu) != 0x3Fu)
		uart_puts("    ⚠ 低 6 位不是全 1，先查上拉/卡槽触点再往下走\r\n");

	/* ---- [1] 初始化 ---- */
	sd_t_cmd0_r1 = 0;
	uart_puts("[1] sd_init() ...\r\n");
	if (!sd_init()) {
		uart_puts("    FAIL 初始化没走完。已走到的量：\r\n");
		uart_puts("      走到第 "); uart_dec(sd_t_step);
		uart_puts(" 步（1=上电时钟 2=CMD0 3=CMD8 4=ACMD41 5=CMD2 6=CMD3 7=CMD7 8=CMD58 9=ACMD6 10=CMD16）\r\n");
		uart_puts("      最近一帧 48 位响应 = ");
		if (sd_t_last_ok) {
			uart_hex(sd_t_last[0], 2); uart_puts(" ");
			uart_hex(sd_t_last[1], 2); uart_puts(" ");
			uart_hex(sd_t_last[2], 2); uart_puts(" ");
			uart_hex(sd_t_last[3], 2);
		} else {
			uart_puts("(超时，没等到起始位)");
		}
		uart_puts("\r\n");
		uart_puts("      cmd0_r1(无响应占位)=0x"); uart_hex(sd_t_cmd0_r1, 2);
		uart_puts("  cmd8_r1=0x"); uart_hex(sd_t_cmd8_r1, 2);
		uart_puts("  cmd8_r7="); uart_hex(sd_t_cmd8_r7[0], 2);
		uart_hex(sd_t_cmd8_r7[1], 2); uart_hex(sd_t_cmd8_r7[2], 2);
		uart_hex(sd_t_cmd8_r7[3], 2);
		uart_puts("\r\n      acmd41 轮数="); uart_dec(sd_t_acmd41_loops);
		uart_puts("  OCR=0x"); uart_hex(sd_t_ocr, 8);
		uart_puts("  cmd58_r1=0x"); uart_hex(sd_t_cmd58_r1, 2);
		uart_puts("  rca=0x"); uart_hex(sd_t_rca, 4);
		uart_puts("  4bit="); uart_dec(sd_t_4bit);
		uart_puts("  r1=0x"); uart_hex(sd_t_r1, 2);
		uart_puts("\r\n");
		uart_puts("      逐步日志(0=没走到 1=OK 2=失败): ");
		for (i = 1; i <= 10u; i = i + 1) {
			uart_dec((unsigned int)sd_t_log[i]);
			uart_puts(" ");
		}
		uart_puts("\r\n      CMD2/R2: ok="); uart_dec(sd_t_r2_ok);
		uart_puts(" 等到起始位用了 "); uart_dec(sd_t_r2_poll);
		uart_puts(" 个时钟\r\n");
		uart_puts("      CMD7 后等 busy: "); uart_dec(sd_t_busy);
		uart_puts(" 个循环（200000 = 超时）\r\n");
		uart_puts("      CMD13 状态字=0x"); uart_hex(sd_t_st13, 8);
		uart_puts("  CURRENT_STATE="); uart_dec((sd_t_st13 >> 9) & 0xFu);
		uart_puts("（0=idle 1=ready 2=ident 3=stby 4=tran）\r\n");
		uart_puts("      ACMD6 前的 CMD55: "); uart_dec(sd_t_c55);
		uart_puts("（1=有响应）\r\n");
#ifdef SD_PROBE_SPI_DIAG
		/* ⚠⚠ 这一步**会把卡按进 SPI 模式**（拉低 DAT3 发 CMD0），之后
		 * 不拔插卡就再也回不到 SD 模式。所以默认不编进来 —— 只有明确
		 * 怀疑"卡卡在 SPI 模式"时才开：
		 *     cproc -D SD_PROBE_SPI_DIAG ...
		 * （这个坑踩过一次：诊断自己把卡弄进 SPI 模式，害得下一轮
		 *   CMD8 也没响应，看起来像驱动坏了。） */
		uart_puts("    -> 用 SPI 模式反查这张卡还在不在：R1=0x");
		uart_hex(diag_spi_alive(), 2);
		uart_puts("\r\n");
		uart_puts("       0x01 = 卡活着，但**卡在 SPI 模式**里（要拔插卡断电才能回）。\n");
		uart_puts("       0xFF = 卡完全没动静，那才是驱动/接线的问题。\n");
#endif
		for (;;) {
		}
	}
	uart_puts("    OK  CMD8 r1=0x"); uart_hex(sd_t_cmd8_r1, 2);
	uart_puts(" r7=");
	uart_hex(sd_t_cmd8_r7[0], 2); uart_hex(sd_t_cmd8_r7[1], 2);
	uart_hex(sd_t_cmd8_r7[2], 2); uart_hex(sd_t_cmd8_r7[3], 2);
	uart_puts("\r\n");

	uart_puts("[2] ACMD41 轮数="); uart_dec(sd_t_acmd41_loops);
	uart_puts("  OCR=0x"); uart_hex(sd_t_ocr, 8);
	uart_puts(sd_ccs ? "  CCS=1 块寻址\r\n" : "  CCS=0 字节寻址\r\n");

	uart_puts("[3] RCA=0x"); uart_hex(sd_t_rca, 4);
	uart_puts("  总线=4bit\r\n");

	/* ---- [4] 读 LBA0，看 MBR 的 55AA 签名 ---- */
	uart_puts("[4] 读 LBA0 ...\r\n");
	if (!sd_read_block(0u, blk)) {
		uart_puts("    FAIL 读 0 号块失败，r1=0x"); uart_hex(sd_t_r1, 2);
		uart_puts("\r\n");
		for (;;) {
		}
	}
	uart_puts("    前 16 字节: ");
	dump(blk, 16);
	uart_puts("    [510..511] = ");
	uart_hex(blk[510], 2); uart_puts(" "); uart_hex(blk[511], 2);
	uart_puts(blk[510] == 0x55u && blk[511] == 0xAAu ?
		  "  <- 55AA，像分区表\r\n" : "  <- 不是 55AA（裸卷/超软盘也正常）\r\n");

	/* ---- [4b] 读卷起始块 2048（SPI 版读出过它的 BPB），核对内容 ----
	 * 这一段是**数据正确性**的判据：LBA0 那张卡上没有正经 MBR，光看它说明不了
	 * 问题；而 2048 应该是 FAT32 引导扇区，偏移 82 处有 "FAT32" 字样、
	 * 510-511 是 55 AA。读对了这一段，就说明 4-bit 通路搬的字节是准的。 */
	uart_puts("[4b] 读 LBA2048（FAT32 引导扇区）...\r\n");
	if (!sd_read_block(2048u, blk)) {
		uart_puts("     FAIL 读不到，r1=0x"); uart_hex(sd_t_r1, 2); uart_puts("\r\n");
	} else {
		uart_puts("    [0..15]  = ");  dump(blk, 16);
		uart_puts("    [82..89] = ");   dump(blk + 82, 8);
		uart_puts("    [510..511] = ");
		uart_hex(blk[510], 2); uart_puts(" "); uart_hex(blk[511], 2);
		uart_puts(blk[510] == 0x55u && blk[511] == 0xAAu ? "  OK 55AA\r\n"
								: "  ⚠ 不是 55AA\r\n");
	}

	/* ---- [5] 连读 32 块量吞吐（和 SPI 版同一把尺）---- */
	TMR_LOAD  = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL  = 1u;

	t0 = TMR_COUNT;
	for (i = 0; i < 32u; i = i + 1)
		sd_read_block(i, blk);
	g_ticks  = t0 - TMR_COUNT;
	g_blocks = 32u;

	uart_puts("[5] 连读 32 块：");
	uart_dec(g_ticks);
	uart_puts(" 拍 = ");
	uart_dec(g_ticks / 27000u);
	uart_puts(" ms，共 ");
	uart_dec(g_blocks * 512u);
	uart_puts(" 字节\r\n");

	uart_puts("=== done ===\r\n");
	for (;;) {
	}
	return 0;
}
