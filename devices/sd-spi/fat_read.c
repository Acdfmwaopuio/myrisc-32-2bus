/*=============================================================================
 * fat_read.c -- 软 SPI + 最小 FAT32 读取器：把卡上的 readme.txt 读出来打串口
 *
 *   不要 FatFs。这里只需要"根目录下按 8.3 短名找一个文件、跟 FAT 链把它的
 *   簇读完"这一件事，手写比搬 6800 行 FatFs 小得多 —— block0 只有 16KB，
 *   而我们是把引导扇区、目录项、FAT 表项一层层自己走一遍。
 *
 *   这张卡上已知的布局（从 PC 上 dump 的 BPB 解析出来的，程序运行时会自己再读一遍）：
 *       FAT32，512B/扇区，**1 扇区/簇**，保留 32 扇区，2 份 FAT，每份 3749 扇区
 *       卷起始 LBA 2048（HiddSec），根目录簇 2
 *         -> FAT#1 @2048+32 = 2080
 *         -> FAT#2 @2080+3749 = 5829
 *         -> 数据区 @2080+2*3749 = 9578，簇 N 在 9578 + (N-2)
 *       根目录里一个 README.TXT，13 字节，内容 "hello world!"
 *
 *   ⚠ 两条实测结论（见 sd_min.c 的注释）：
 *     1) CMD 的 CRC7 必须算真的，不能发 0xFF —— 否则卡回 R1=0x09(CRC 错)，
 *        初始化会一直卡在 idle。
 *     2) **这张卡 CCS=1 = 块寻址**（虽然只有 240MB）。所以 CMD17 的地址直接
 *        给**块号**，不要 *512。下面用 `blk_addr()` 把这件事收在一处。
 *
 *   接线：pin49=gpio[2]=MISO  pin55=gpio[3]=MOSI  pin48=gpio[4]=SCK  pin51=gpio[5]=CS
 *
 *   跑法：
 *     python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
 *         --prog devices/sd-spi/fat_read.c --no-run --no-verify
 *     用户串口 /dev/ttyUSB0 @115200
 *===========================================================================*/

#define SOSPI_MISO_BIT 2
#define SOSPI_MOSI_BIT 3
#define SOSPI_SCK_BIT  4
#define SOSPI_CS_BIT   5
#define SOSPI_DLY      0

#include "../soft-spi/soft_spi.h"

#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

/*========================================================================
 * 串口
 *========================================================================*/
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
	if (d < 10) uart_putc('0' + d);
	else        uart_putc('a' + d - 10);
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

/*========================================================================
 * SD 卡 SPI 模式
 *========================================================================*/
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

/* 发一个命令帧（CS 必须已经拉低），返回 R1 */
static unsigned int cmd_frame(unsigned int cmd, unsigned int addr)
{
	unsigned int fb[5], r1;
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

	r1 = 0xFFu;
	for (i = 0; i < 16; i = i + 1) {
		r1 = sospi_xfer(0xFFu);
		if ((r1 & 0x80u) == 0)
			break;
	}
	return r1;
}

/* 块寻址 / 字节寻址的差别**只在这里**
 *   CCS=1（SDHC/SDXC）: 命令参数就是块号
 *   CCS=0（SDSC）     : 命令参数是字节地址 = 块号 * 512              */
static unsigned int g_ccs = 1;

static unsigned int blk_addr(unsigned int blk)
{
	if (g_ccs)
		return blk;
	return blk << 9;
}

/* 读一个 512 字节块，返回 1 = 成功 */
static int rd_block(unsigned int blk, unsigned char *buf)
{
	unsigned int r1, tok;
	int i;

	sospi_begin();
	r1 = cmd_frame(17u, blk_addr(blk));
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
	sospi_xfer(0xFFu);		/* CRC16 高 */
	sospi_xfer(0xFFu);		/* CRC16 低 */
	sospi_end();
	return 1;
}

/* 初始化（CMD0 -> CMD8 -> ACMD41 -> CMD58）。返回 1 = 成功。 */
static int sd_init(void)
{
	unsigned int r1, i;
	unsigned char ex[4];

	sospi_init();

	sospi_begin();
	r1 = cmd_frame(0u, 0x00000000u);
	uart_puts("  CMD0  R1=0x"); uart_hex(r1, 2);
	if (r1 != 0x01u) {
		uart_puts(" (不是 0x01，可能没进 SPI 模式)\r\n");
		sospi_end();
		return 0;
	}
	uart_puts("\r\n");

	r1 = cmd_frame(8u, 0x000001AAu);
	uart_puts("  CMD8  R1=0x"); uart_hex(r1, 2);
	if ((r1 & 0x80u) == 0u) {
		sospi_recv(ex, 4);
		uart_puts(" R7=");
		for (i = 0; i < 4; i = i + 1) {
			uart_hex((unsigned int)ex[i], 2);
		}
	}
	uart_puts("\r\n");
	sospi_end();

	/* ACMD41 循环 */
	for (i = 0; i < 128; i = i + 1) {
		sospi_begin();
		r1 = cmd_frame(55u, 0u);
		if (r1 <= 0x01u)
			r1 = cmd_frame(41u, 0x40100000u);
		sospi_end();
		if (r1 == 0x00u)
			break;
	}
	uart_puts("  ACMD41 轮数="); uart_dec(i);
	uart_puts(" R1=0x"); uart_hex(r1, 2);
	uart_puts("\r\n");
	if (r1 != 0x00u)
		return 0;

	/* CMD58 拿 OCR，看 CCS 决定寻址方式 */
	sospi_begin();
	r1 = cmd_frame(58u, 0u);
	uart_puts("  CMD58 R1=0x"); uart_hex(r1, 2);
	if ((r1 & 0x80u) == 0u) {
		unsigned int ocr;
		sospi_recv(ex, 4);
		ocr = ((unsigned int)ex[0] << 24) | ((unsigned int)ex[1] << 16)
		    | ((unsigned int)ex[2] <<  8) | (unsigned int)ex[3];
		g_ccs = (ocr & 0x40000000u) ? 1u : 0u;
		uart_puts(" OCR=");
		for (i = 0; i < 4; i = i + 1)
			uart_hex((unsigned int)ex[i], 2);
		uart_puts(g_ccs ? "  CCS=1 块寻址" : "  CCS=0 字节寻址");
	}
	uart_puts("\r\n");
	sospi_end();
	return 1;
}

/*========================================================================
 * 最小 FAT32
 *========================================================================*/
static unsigned char sec[512];

/*========================================================================
 * 取值助手（变量下标）
 *
 *   这三个助手把偏移当**变量**传进去，多字节字段的拼装也收在一处，所以
 *   解析代码一直这么写。它们的来历不值一提，但有一条历史必须留在这：
 *
 *   ⚠ 2026-10 的工具链 bug：C 后端在常量下标（`sec[0x0D]`）时发的是
 *     `lui rd, <偏移>` —— 把符号**整个丢掉了**，于是读的是绝对地址 0x0D
 *     而不是 `sec+0x0D`，而且汇编、链接全程不报错。当时 `sec[0x0D]` 读出
 *     0x10、`sec[0x10]` 读出 0x01（正好是把偏移当成了别的东西），只能靠
 *     "只用变量下标"绕开。现在汇编器支持 `label + N` 操作数、后端发
 *     `lui rd, sym+off` / `addi rd, rd, sym+off`，这条路是通的（汇编器那边
 *     有 test_reloc_addend 盯着字节编码）。
 *
 *   main() 里留了一条 [chk ] 自检：拿常量下标和变量下标读同一个字节比对。
 *========================================================================*/
static unsigned int g8(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o];
}

static unsigned int g16(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o] | ((unsigned int)p[o + 1u] << 8);
}

static unsigned int g32(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o]
	     | ((unsigned int)p[o + 1u] << 8)
	     | ((unsigned int)p[o + 2u] << 16)
	     | ((unsigned int)p[o + 3u] << 24);
}

/* BPB 解析出来的几个数 */
static unsigned int f_spc     = 1;	/* 扇区/簇 */
static unsigned int f_rsvd    = 0;	/* 保留扇区数 */
static unsigned int f_nfat    = 0;	/* FAT 份数 */
static unsigned int f_fatsz   = 0;	/* 每份 FAT 的扇区数 */
static unsigned int f_rootclu = 0;	/* 根目录起始簇 */
static unsigned int f_vol     = 0;	/* 卷起始块号（= HiddSec） */
static unsigned int f_fat1    = 0;	/* FAT#1 起始块号 */
static unsigned int f_data    = 0;	/* 数据区起始块号（簇 2 所在） */

static unsigned int clu_to_blk(unsigned int clu)
{
	return f_data + (clu - 2u) * f_spc;
}

/* 读 FAT 表里第 clu 簇的下一簇 */
static unsigned int fat_next(unsigned int clu)
{
	unsigned int byteoff = clu * 4u;
	unsigned int blk     = f_fat1 + (byteoff >> 9);
	unsigned int off     = byteoff & 511u;

	if (!rd_block(blk, sec))
		return 0x0FFFFFFFu;	/* 读失败当结束，别死循环 */
	return g32(sec, off) & 0x0FFFFFFFu;
}

/* 把一个 8.3 名字打成 "README.TXT" 的样子；返回 1 = 目录项有效且不是 LFN/卷标 */
static int ent_name(unsigned char *e, char *out)
{
	int i, k = 0;

	if (g8(e, 0u) == 0x00u)		/* 到目录尾了 */
		return 0;
	if (g8(e, 0u) == 0xE5u)		/* 已删除 */
		return -1;
	if ((g8(e, 11u) & 0x3Fu) == 0x0Fu)	/* LFN 项 */
		return -1;
	if (g8(e, 11u) & 0x08u)		/* 卷标 */
		return -1;

	for (i = 0; i < 8; i = i + 1) {
		if (g8(e, i) == ' ')
			break;
		out[k++] = (char)g8(e, i);
	}
	if (g8(e, 8u) != ' ') {
		out[k++] = '.';
		for (i = 8; i < 11; i = i + 1) {
			if (g8(e, i) == ' ')
				break;
			out[k++] = (char)g8(e, i);
		}
	}
	out[k] = 0;
	return 1;
}

/* 比较 8.3 原始名（11 字节，空格填充），大小写不敏感 */
static int name_eq(unsigned char *e, char *want)
{
	int i;
	for (i = 0; i < 11; i = i + 1) {
		unsigned char a = (unsigned char)g8(e, i);
		unsigned char b = (unsigned char)want[i];
		if (a >= 'a' && a <= 'z')
			a = (unsigned char)(a - 32);
		if (b >= 'a' && b <= 'z')
			b = (unsigned char)(b - 32);
		if (a != b)
			return 0;
	}
	return 1;
}

int main(void)
{
	unsigned int i, clu, next, sz, got;
	char nm[16];
	unsigned char *e;

	UART_DIV = 233;

	uart_puts("\r\n\r\n=== fat_read: 从 TF 卡 FAT32 里读一个文件 ===\r\n");

	if (!sd_init()) {
		uart_puts("!! 卡初始化失败，后面不用做了\r\n");
		while (1) {
		}
	}

	/* ---- 读卷起始的 FAT32 引导扇区（这张卡在 LBA 2048）---- */
	/* 先读 0 号块看看是不是 MBR / 空表，再读 2048。这张卡 0 号是空 MBR。 */
	if (!rd_block(2048u, sec)) {
		uart_puts("!! 读 LBA 2048 失败\r\n");
		while (1) {
		}
	}

	/* 先把读回来的头 32 字节原样打出来 —— 后面 BPB 解析如果对不上，
	 * 这一段能立刻分清是"读错了"还是"解析/寻址错了"。 */
	uart_puts("[raw ] ");
	for (i = 0; i < 32; i = i + 1) {
		uart_hex((unsigned int)sec[i], 2);
		uart_putc(' ');
	}
	uart_puts("\r\n");

	f_vol     = g32(sec, 0x1Cu);		/* HiddSec */
	f_spc     = sec[0x0D];			/* 常量下标 */
	f_rsvd    = g16(sec, 0x0Eu);
	f_nfat    = sec[0x10];			/* 常量下标 */
	f_fatsz   = g32(sec, 0x24u);		/* FATSz32 */
	f_rootclu = g32(sec, 0x2Cu);		/* RootClus */

	/* 工具链自检：同一个字节，常量下标和变量下标必须读出一致的值。
	 * 上面那两种写法混着用，正好把"常量下标"这条路径压在板上跑一遍 ——
	 * 2026-10 的回归就是死在这里（见 g8 上面的注释）。 */
	if (sec[0x0D] != g8(sec, 0x0Du) || sec[0x10] != g8(sec, 0x10u)) {
		uart_puts("[chk ] !! 常量下标 != 变量下标，C 工具链回归了\r\n");
	} else {
		uart_puts("[chk ] 常量下标 == 变量下标，OK\r\n");
	}

	if (f_vol == 0u)
		f_vol = 2048u;			/* 兜底：这张卡的卷就在 2048 */
	f_fat1 = f_vol + f_rsvd;
	f_data = f_fat1 + f_nfat * f_fatsz;

	uart_puts("[BPB ] OEM=");
	for (i = 3; i < 11; i = i + 1)
		uart_putc((sec[i] >= 32 && sec[i] < 127) ? (int)sec[i] : '.');
	uart_puts("  簇大小=");
	uart_dec(f_spc * 512u);
	uart_puts(" 字节  FAT=");
	uart_dec(f_nfat);
	uart_puts(" 份 x ");
	uart_dec(f_fatsz);
	uart_puts(" 扇区  根簇=");
	uart_dec(f_rootclu);
	uart_puts("\r\n      卷起始块=");
	uart_dec(f_vol);
	uart_puts("  FAT#1@");
	uart_dec(f_fat1);
	uart_puts("  数据区@");
	uart_dec(f_data);
	uart_puts("\r\n");

	/* ---- 扫根目录，找 README.TXT ---- */
	uart_puts("[root] 扫根目录（簇 ");
	uart_dec(f_rootclu);
	uart_puts("）...\r\n");

	clu = f_rootclu;
	got = 0;
	while (clu >= 2u && clu < 0x0FFFFFF8u && !got) {
		int n, k;

		if (!rd_block(clu_to_blk(clu), sec)) {
			uart_puts("!! 读目录簇失败\r\n");
			break;
		}
		for (n = 0; n < 16; n = n + 1) {
			int v;
			e = &sec[n * 32];
			v = ent_name(e, nm);
			if (v == 0)
				break;		/* 目录尾 */
			if (v < 0)
				continue;
			uart_puts("       ");
			uart_puts(nm);
			uart_puts("  attr=0x");
			uart_hex(g8(e, 11u), 2);
			uart_puts("  首簇=");
			k = (int)g16(e, 20u);
			uart_dec((unsigned int)((k << 16) | (int)g16(e, 26u)));
			uart_puts("  大小=");
			uart_dec(g32(e, 28u));
			uart_puts("\r\n");

			if (name_eq(e, "README  TXT")) {
				got = 1;
				sz  = g32(e, 28u);
				clu = (g16(e, 20u) << 16) | g16(e, 26u);
				uart_puts("       >>> 命中，开始读\r\n");
				break;
			}
		}
		if (!got) {
			next = fat_next(clu);
			clu = next;
		}
	}

	if (!got) {
		uart_puts("!! 没找到 README.TXT\r\n");
		while (1) {
		}
	}

	/* ---- 跟着簇链把文件读完 ---- */
	uart_puts("[file] 内容:\r\n");
	uart_puts("----8<----\r\n");

	got = 0;
	while (clu >= 2u && clu < 0x0FFFFFF8u && got < sz) {
		unsigned int lim = sz - got;

		if (!rd_block(clu_to_blk(clu), sec)) {
			uart_puts("\r\n!! 读数据簇失败\r\n");
			break;
		}
		if (lim > 512u)
			lim = 512u;
		for (i = 0; i < lim; i = i + 1)
			uart_putc((int)sec[i]);
		got = got + lim;
		clu = fat_next(clu);
	}

	uart_puts("\r\n---->8----\r\n");
	uart_puts("[file] 共 ");
	uart_dec(got);
	uart_puts(" 字节\r\n");
	uart_puts("=== done ===\r\n");

	while (1) {
	}
	return 0;
}
