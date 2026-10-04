/*=============================================================================
 * sd_probe.c -- 软件 SPI 探 TF 卡（SPI 模式），用户串口输出
 *
 *   接线（本板引脚号 -> gpio 位号，见 tops/dbg/dbg.cst）：
 *       pin 49 = gpio[2] = MISO   <- 卡的 DAT0
 *       pin 55 = gpio[3] = MOSI   -> 卡的 CMD
 *       pin 48 = gpio[4] = SCK    -> 卡的 CLK
 *       pin 51 = gpio[5] = CS     -> 卡的 DAT3
 *       （卡座上的 DAT1/DAT2 悬空或卡内部弱上拉即可，SPI 模式不用）
 *
 *   ⚠⚠ 上电第一件事看 [1] 行：准双向口写 1 = 高阻，所以 SCK/MOSI/CS
 *       **必须有上拉**，否则从机看不到高电平。特别是 **SCK** —— SD 规范里
 *       CLK 由主机推挽驱动，卡内部**不给它上拉**，没有外部上拉就完全跑不了。
 *
 *   这张测试卡已知信息（从 PC 上 dump 的 BPB 解析出来的）：
 *       240 MiB，**SDSC**（< 2GB，所以 SPI 模式下是**字节寻址**，地址 = 扇区*512）
 *       FAT32，簇 512 字节，卷起始 **LBA 2048**，序列号 1E11-D512
 *       根目录里一个 readme.txt = "hello world!"
 *       ⚠ 卡上现在**没有分区表**（LBA 0 是空 MBR），要看 FAT32 得直接读 LBA 2048
 *
 *   编译/下载：
 *     python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
 *             --prog devices/sd-spi/sd_probe.c --secs 60
 *   然后： python3 devices/mpu6050/mpu6050_term.py
 *===========================================================================*/

/* ---- 引脚 ---- */
#define SOSPI_MISO_BIT 2	/* pin 49 */
#define SOSPI_MOSI_BIT 3	/* pin 55 */
#define SOSPI_SCK_BIT  4	/* pin 48 */
#define SOSPI_CS_BIT   5	/* pin 51 */
#define SOSPI_DLY      0	/* 0 = 最快；接线长/没上拉时可以调大 */

#include "../soft-spi/soft_spi.h"

/* ---- MMIO ---- */
#define UART_DATA (*(volatile unsigned int *)(-0xC00))	/* 0xFFFF_F400 */
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

/* 定时器通道 0（0xFFFF_EC00）—— 拿来当**自由运行周期计数器**用。
 * 语义见 devices/timers/hsbus_timer.v：写 LOAD=0xFFFFFFFF 再使能，
 * COUNT 每拍减 1；两次相减就是经过的拍数（32 位回绕，差值仍对）。 */
#define TMR_CTRL  (*(volatile unsigned int *)(-0x1400))
#define TMR_LOAD  (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT (*(volatile unsigned int *)(-0x13F8))

/*========================================================================
 * 用户串口
 *========================================================================*/
static void uart_putc(int c)
{
	while ((UART_STAT & 1u) == 0) {	/* 等 tx_ready */
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void uart_puts(char *s)
{
	while (*s)
		uart_putc((int)*s++);
}

static void uart_puthex4(int d)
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
		uart_puthex4((int)((v >> i) & 0xFu));
}

/* 十进制：不用 / 和 %（默认构建把乘除单元裁掉了），走 10 的幂表 */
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

static void uart_dec_signed(int v)
{
	if (v < 0) {
		uart_putc('-');
		uart_dec(~(unsigned int)v + 1u);
	} else {
		uart_dec((unsigned int)v);
	}
}

/*========================================================================
 * 周期计数器
 *========================================================================*/
static void cyc_init(void)
{
	TMR_LOAD  = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL  = 1u;			/* EN=1，SRC=0 = 内部时钟，每拍减 1 */
}

static unsigned int cyc_now(void)
{
	return TMR_COUNT;
}

/*========================================================================
 * SD 卡 SPI 模式协议
 *
 *   命令帧 = 0x40|cmd, arg[31:24], arg[23:16], arg[15:8], arg[7:0], crc
 *   CRC 只有 CMD0(0x95) 和 CMD8(0x87) 是必须对的，之后卡的 CRC 校验默认关，
 *   其余一律发 0xFF（这是沿用多年的通行做法）。
 *========================================================================*/
static unsigned int sd_cmd_frame(unsigned int cmd, unsigned int addr,
				 unsigned int crc)
{
	unsigned int r1;
	int i;

	sospi_xfer(0xFFu);				/* 1 个字节的间隔 */
	sospi_xfer(0x40u | (cmd & 0x3Fu));
	sospi_xfer((addr >> 24) & 0xFFu);
	sospi_xfer((addr >> 16) & 0xFFu);
	sospi_xfer((addr >>  8) & 0xFFu);
	sospi_xfer( addr        & 0xFFu);
	sospi_xfer(crc & 0xFFu);

	/* 等 R1：最高位为 0 的那个字节。最多 16 次。 */
	r1 = 0xFFu;
	for (i = 0; i < 16; i = i + 1) {
		r1 = sospi_xfer(0xFFu);
		if ((r1 & 0x80u) == 0)
			break;
	}
	return r1;					/* 0xFF = 超时（没响应） */
}

/* 发命令 + 打印结果。返回 R1，超时时 buf 不填。 */
static unsigned int sd_cmd(unsigned int cmd, unsigned int addr,
			   unsigned int crc, unsigned char *extra, int nextra)
{
	unsigned int r1;

	sospi_begin();
	r1 = sd_cmd_frame(cmd, addr, crc);
	if (nextra > 0 && r1 != 0xFFu)
		sospi_recv(extra, nextra);
	sospi_end();
	return r1;
}

/* 读一个 512 字节块（CMD17）。返回 1 = 成功。 */
static int sd_read_block(unsigned int lba, unsigned char *buf)
{
	unsigned int r1, tok;
	int i;

	sospi_begin();
	r1 = sd_cmd_frame(17u, lba, 0xFFu);
	if (r1 != 0x00u) {
		sospi_end();
		return 0;
	}
	/* 等数据起始 token 0xFE（卡可能先吐若干 0xFF） */
	tok = 0xFFu;
	for (i = 0; i < 100000; i = i + 1) {
		tok = sospi_xfer(0xFFu);
		if (tok != 0xFFu)
			break;
	}
	if (tok != 0xFEu) {
		sospi_end();
		return 0;
	}
	sospi_recv(buf, 512);
	sospi_xfer(0xFFu);				/* CRC16 高 */
	sospi_xfer(0xFFu);				/* CRC16 低 */
	sospi_end();
	return 1;
}

/* 把 CMD 线（= MOSI，pin 55）**当输入**采一个字节：
 *   释放 MOSI（准双向写 1 = 高阻），然后打 8 个 SCK 并读回 gpio[3]。
 * 用途：CS 如果没接到卡的 DAT3，卡就不进 SPI 模式 —— 但它会在 **CMD** 上
 * 按 SD 模式应答。所以"CMD 线上有没有动静"能直接区分：
 *   有  -> 卡活着、在 SD 模式 -> **CS 没到卡**
 *   没有-> 卡看不到时钟/命令，或没上电
 * ⚠ 正常 SPI 模式下 MOSI 是主机独占的，卡不会驱动它，所以这里读到 0xff。 */
static unsigned int mosi_pin_xfer(void)
{
	unsigned int rx = 0;
	int k;

	for (k = 7; k >= 0; k = k - 1) {
		sospi_odr = sospi_odr | sospi_mosi_m;	/* 释放 MOSI */
		sospi_commit();
		sospi_odr = sospi_odr | sospi_sck_m;	/* SCK 高 */
		sospi_commit();
		if (SOSPI_GPIO_IDR & sospi_mosi_m)
			rx = rx | (1u << k);
		sospi_odr = sospi_odr & ~sospi_sck_m;	/* SCK 低 */
		sospi_commit();
	}
	return rx;
}

/*========================================================================
 * 主流程
 *========================================================================*/
static unsigned char blk[512];

int main(void)
{
	unsigned int lm, r1, c0, c1, cyc;
	unsigned char extra[16];
	int i, n, ok;

	/* 波特率：27MHz / 115200 - 1 = 233。
	 * ⚠ uart_dev 的 DIV 复位值是 116（那是给 13.5MHz 用的），板上跑 27MHz，
	 *   不写这一句就是**全是乱码**——第一次跑就踩了。必须写**字**，别只写低字节。 */
	UART_DIV = 233;

	uart_puts("\r\n\r\n=== sd_probe: 软件 SPI 探 TF 卡 ===\r\n");
	uart_puts("MISO=pin49/gpio2  MOSI=pin55/gpio3  SCK=pin48/gpio4  CS=pin51/gpio5\r\n\r\n");

	/*---------------------------------------------------------------
	 * [1] 线电平自检 —— 最要紧的一步
	 *-------------------------------------------------------------*/
	uart_puts("[1] line check (bit0=MISO 1=MOSI 2=SCK 3=CS 可拉高; bit4/5/6=MOSI/SCK/CS 强低却读回1)\r\n");
	lm = sospi_lines();
	uart_puts("    mask=0x");
	uart_hex(lm, 2);
	uart_puts("  can-go-high:");
	if (lm & 1u) uart_puts(" MISO");
	if (lm & 2u) uart_puts(" MOSI");
	if (lm & 4u) uart_puts(" SCK");
	if (lm & 8u) uart_puts(" CS");
	uart_puts("\r\n");
	if (lm & 0x70u) {
		uart_puts("    ⚠ 强拉低却读回 1:");
		if (lm & 0x10u) uart_puts(" MOSI(pin55)");
		if (lm & 0x20u) uart_puts(" SCK(pin48)");
		if (lm & 0x40u) uart_puts(" CS(pin51)");
		uart_puts("\r\n      -> 很可能是**卡在驱动这根线**（我们强低和卡的推挽在打架）\r\n");
	}
	if (!sospi_lines_ok(lm)) {
		uart_puts("    !! FAIL: MOSI/SCK/CS 没能全部拉高 -> **缺上拉电阻**\r\n");
		uart_puts("       准双向口写 1 = 高阻，SPI 的 SCK/MOSI/CS 必须有上拉。\r\n");
		uart_puts("       需要上拉的脚（外部 4.7k 到 3V3）：\r\n");
		if (!(lm & 4u))
			uart_puts("         -> SCK  = pin 48 (gpio[4])   ★必须！SD 卡内部不给 CLK 上拉\r\n");
		if (!(lm & 8u))
			uart_puts("         -> CS   = pin 51 (gpio[5])\r\n");
		if (!(lm & 2u))
			uart_puts("         -> MOSI = pin 55 (gpio[3])   （CMD 线，卡内部常有弱上拉）\r\n");
		uart_puts("       另一条路：tops/dbg/dbg.cst 里这几脚改成 PULL_MODE=UP 后重出比特流\r\n");
		uart_puts("       （MISO 是输入，不参与判定。）\r\n");
	} else {
		uart_puts("    OK: 三根输出脚都能拉高 ✓\r\n");
	}

	/*---------------------------------------------------------------
	 * [1d] 交叉检查：依次把**一根**脚强拉低，其余全释放，看别家跟不跟
	 *      正常：只有被拉低的那根读 0，另外三根都读 1。
	 *      **别的脚跟着掉 = 两根线短路/接成一坨了。**
	 *      ⚠ 卡可能驱动 MISO/CMD，所以 MISO 那一列偶尔为 0 不一定是短，
	 *        但"其它三列跟着某一行掉"就是实锤。
	 *-------------------------------------------------------------*/
	uart_puts("[1d] 交叉检查（依次拉低一根，看别家跟不跟）:\r\n");
	{
		unsigned int bits[4], rw, all, v;

		bits[0] = sospi_miso_m;
		bits[1] = sospi_mosi_m;
		bits[2] = sospi_sck_m;
		bits[3] = sospi_cs_m;
		all = bits[0] | bits[1] | bits[2] | bits[3];

		for (rw = 0; rw < 4; rw = rw + 1) {
			sospi_odr = sospi_odr | all;		/* 全释放 */
			sospi_odr = sospi_odr & ~bits[rw];	/* 只拉低第 rw 根 */
			sospi_commit();
			sospi_settle();
			v = SOSPI_GPIO_IDR;
			uart_puts("     拉低 ");
			if (rw == 0) uart_puts("MISO(49)");
			if (rw == 1) uart_puts("MOSI(55)");
			if (rw == 2) uart_puts("SCK (48)");
			if (rw == 3) uart_puts("CS  (51)");
			uart_puts(" -> 其余读数 MISO=");
			uart_dec((v & bits[0]) ? 1u : 0u);
			uart_puts(" MOSI=");
			uart_dec((v & bits[1]) ? 1u : 0u);
			uart_puts(" SCK=");
			uart_dec((v & bits[2]) ? 1u : 0u);
			uart_puts(" CS=");
			uart_dec((v & bits[3]) ? 1u : 0u);
			uart_puts("\r\n");
		}
		sospi_sck_idle();
		sospi_commit();
	}

	/*---------------------------------------------------------------
	 * [1b] 回环自检 —— **一根跳线把 MOSI(pin55) 和 MISO(pin49) 短接**
	 *      过了 = FPGA 侧（引脚 + 软件收发时序）完全正常，问题在卡那边
	 *      ⚠ 短接前把卡的 DAT0 那根拔掉，免得卡和 MOSI 抢线
	 *-------------------------------------------------------------*/
	uart_puts("[1b] loopback (跳线短接 MOSI pin55 <-> MISO pin49):\r\n");
	{
		unsigned int pat[4], got, bad = 0;

		pat[0] = 0xA5u; pat[1] = 0x5Au; pat[2] = 0x0Fu; pat[3] = 0xF0u;
		sospi_begin();
		for (i = 0; i < 4; i = i + 1) {
			got = sospi_xfer(pat[i]) & 0xFFu;
			uart_puts("     发 0x");
			uart_hex(pat[i], 2);
			uart_puts("  收 0x");
			uart_hex(got, 2);
			if (got == (pat[i] & 0xFFu)) {
				uart_puts("  == OK\r\n");
			} else {
				uart_puts("  != \r\n");
				bad = bad + 1;
			}
		}
		sospi_end();
		if (bad == 0)
			uart_puts("     -> **回环通过**：FPGA 引脚 + 软件时序都对，"
				  "问题在卡那边的接线\r\n");
		else
			uart_puts("     -> 没短接（或不一致）；这一项不测也不影响别的\r\n");
	}

	/*---------------------------------------------------------------
	 * [1c] MISO 长观察：CS 低，连灌 256 个字节，看 MISO 有没有动过
	 *      卡只要活着（不论 SPI 还是 SD 模式）通常总会驱动一下
	 *-------------------------------------------------------------*/
	uart_puts("[1c] MISO 长观察: CS 低 + 灌 256 字节 -> ");
	{
		unsigned int v, nlow = 0, fl = 0x100u;

		sospi_begin();
		for (i = 0; i < 256; i = i + 1) {
			v = sospi_xfer(0xFFu) & 0xFFu;
			if (v != 0xFFu) {
				nlow = nlow + 1;
				if (fl == 0x100u)
					fl = v;
			}
		}
		sospi_end();
		uart_puts("非 0xff 的有 ");
		uart_dec(nlow);
		uart_puts("/256 个");
		if (nlow) {
			uart_puts("，第一个 = 0x");
			uart_hex(fl, 2);
		}
		uart_puts("\r\n");
	}

	/*---------------------------------------------------------------
	 * [2] 周期计数器自检
	 *-------------------------------------------------------------*/
	cyc_init();
	c0 = cyc_now();
	for (i = 0; i < 1000; i = i + 1) {
	}
	c1 = cyc_now();
	uart_puts("[2] cycle counter: 1000 次空循环用了 ");
	uart_dec(c0 - c1);
	uart_puts(" 拍\r\n");

	/*---------------------------------------------------------------
	 * [3] 上电序列 + CMD0
	 *-------------------------------------------------------------*/
	sospi_init();					/* CS 释放 + 80 个时钟 */

	uart_puts("[3] CMD0  -> ");
	r1 = sd_cmd(0u, 0x00000000u, 0x95u, 0, 0);
	uart_puts("R1=0x");
	uart_hex(r1, 2);
	if (r1 == 0x01u)
		uart_puts("  OK (idle)  -> 卡已进入 SPI 模式\r\n");
	else if (r1 == 0xFFu)
		uart_puts("  FAIL: 无响应（没有上拉 / 没接 MISO / 卡没上电）\r\n");
	else
		uart_puts("  ?? 非预期\r\n");

	/*---------------------------------------------------------------
	 * [3b] CMD0 的**原始**响应字节 —— 看 MISO 到底在不在动
	 *      （全 0xff = MISO 被上拉钉死：要么卡不应答，要么这根没接上）
	 *-------------------------------------------------------------*/
	uart_puts("[3b] CMD0 raw 16 bytes: ");
	{
		unsigned int nff = 0, nchg = 0, prev = 0x100u, v;

		sospi_begin();
		sospi_xfer(0xFFu);
		sospi_xfer(0x40u); sospi_xfer(0x00u); sospi_xfer(0x00u);
		sospi_xfer(0x00u); sospi_xfer(0x00u); sospi_xfer(0x95u);
		for (i = 0; i < 16; i = i + 1) {
			v = sospi_xfer(0xFFu) & 0xFFu;
			uart_hex(v, 2);
			uart_putc(' ');
			if (v == 0xFFu)
				nff = nff + 1;
			if (v != prev) {
				nchg = nchg + 1;
				prev = v;
			}
		}
		sospi_end();
		uart_puts("\r\n     其中 0xff 有 ");
		uart_dec(nff);
		uart_puts("/16 个；MISO 变化 ");
		uart_dec(nchg);
		uart_puts(" 次\r\n");
		if (nchg <= 1)
			uart_puts("     -> MISO **一动不动**：卡没应答，或 MISO 那根没接上"
				  "（被上拉钉在 1）\r\n");
	}

	/*---------------------------------------------------------------
	 * [3c] 降速扫描 —— 分开"太快/信号完整性"和"根本没接对"
	 *-------------------------------------------------------------*/
	uart_puts("[3c] CMD0 at slower SPI clocks:\r\n");
	{
		unsigned int dl[4];
		unsigned int rr;

		dl[0] = 0u; dl[1] = 8u; dl[2] = 64u; dl[3] = 400u;
		for (i = 0; i < 4; i = i + 1) {
			sospi_set_dly(dl[i]);
			sospi_init();
			rr = sd_cmd(0u, 0x00000000u, 0x95u, 0, 0);
			uart_puts("     dly=");
			uart_dec(dl[i]);
			uart_puts(" -> R1=0x");
			uart_hex(rr, 2);
			if (rr == 0x01u)
				uart_puts("   OK!\r\n");
			else
				uart_puts("\r\n");
		}
		sospi_set_dly(0u);
		sospi_init();
	}

	/*---------------------------------------------------------------
	 * [3d] 把 CMD 线当输入采 —— 判断"卡在不在 SD 模式"
	 *      有动静 = 卡活着但在 SD 模式 = **CS 没接到卡的 DAT3**
	 *-------------------------------------------------------------*/
	uart_puts("[3d] CMD(pin55) 线上的动静: ");
	{
		unsigned int v, nlow = 0, fl = 0x100u;

		sospi_begin();
		sospi_xfer(0xFFu);
		sospi_xfer(0x40u); sospi_xfer(0x00u); sospi_xfer(0x00u);
		sospi_xfer(0x00u); sospi_xfer(0x00u); sospi_xfer(0x95u);
		for (i = 0; i < 16; i = i + 1) {
			v = mosi_pin_xfer() & 0xFFu;
			if (v != 0xFFu) {
				nlow = nlow + 1;
				if (fl == 0x100u)
					fl = v;
			}
		}
		sospi_end();
		uart_puts("非 0xff 有 ");
		uart_dec(nlow);
		uart_puts("/16");
		if (nlow) {
			uart_puts("，第一个 = 0x");
			uart_hex(fl, 2);
		}
		uart_puts("\r\n");
		if (nlow)
			uart_puts("     -> **卡在 CMD 上应答了 = 卡在 SD 模式 = CS 没到卡的 DAT3**\r\n");
		else
			uart_puts("     -> CMD 上也没动静：卡看不到时钟/命令，或没上电"
				  "（两条数据线都是死的）\r\n");
	}

	/*---------------------------------------------------------------
	 * [3e] CS 高 / CS 低 对两根数据线的影响
	 *
	 *   这一条能分开两个一直分不清的可能：
	 *     卡在响应片选（CS=1 / CS=0 读到不同电平）
	 *        -> CS 是通的、卡在 SPI 模式；那它就该在 DAT0 上应答。既然我们在
	 *           "MISO=pin49" 上读不到，就说明 **MOSI/MISO 接反了** ——
	 *           我们当成 MOSI 的 pin55 其实是卡的 DAT0，释放后读它读到的
	 *           就是卡在驱动的电平。
	 *     卡对片选毫无反应（两种情况一样）
	 *        -> 卡没在响应 CS：要么它还在 SD 模式，要么那两根根本没接到卡上。
	 *   ⚠ 故意**不打时钟**，只动 CS 电平，避免改变卡的状态。
	 *-------------------------------------------------------------*/
	uart_puts("[3e] CS 高/低 对数据线的影响: ");
	{
		unsigned int hm, lm2, mi, li;

		sospi_end();				/* CS 释放（高） */
		sospi_settle();
		sospi_odr = sospi_odr | sospi_mosi_m;	/* 释放 MOSI，当输入读 */
		sospi_commit();
		sospi_settle();
		hm = (SOSPI_GPIO_IDR & sospi_mosi_m) ? 1u : 0u;
		mi = (SOSPI_GPIO_IDR & sospi_miso_m) ? 1u : 0u;

		sospi_begin();				/* CS 拉低（选中） */
		sospi_settle();
		lm2 = (SOSPI_GPIO_IDR & sospi_mosi_m) ? 1u : 0u;
		li  = (SOSPI_GPIO_IDR & sospi_miso_m) ? 1u : 0u;

		uart_puts("CS=1 时 MOSI=");
		uart_dec(hm);
		uart_puts(" MISO=");
		uart_dec(mi);
		uart_puts("  |  CS=0 时 MOSI=");
		uart_dec(lm2);
		uart_puts(" MISO=");
		uart_dec(li);
		uart_puts("\r\n");
		if (hm != lm2 || mi != li)
			uart_puts("     -> **卡在响应片选**：CS 通了、卡在 SPI 模式。既然"
				  " MISO(pin49) 读不到，\r\n        那 MOSI/MISO 很可能**接反了**"
				  "（pin55 其实是卡的 DAT0）\r\n");
		else
			uart_puts("     -> 卡对片选没反应（像还在 SD 模式，或那两根没接到卡）\r\n");
		sospi_end();
	}

	/*---------------------------------------------------------------
	 * [4] CMD8 (SEND_IF_COND) -> R7
	 *-------------------------------------------------------------*/
	uart_puts("[4] CMD8  arg=000001aa -> ");
	r1 = sd_cmd(8u, 0x000001AAu, 0x87u, extra, 4);
	uart_puts("R1=0x");
	uart_hex(r1, 2);
	if (r1 == 0x01u) {
		uart_puts("  R7=");
		for (i = 0; i < 4; i = i + 1) {
			uart_hex((unsigned int)extra[i], 2);
			uart_puts(" ");
		}
		if (extra[2] == 0x01u && extra[3] == 0xAAu)
			uart_puts(" OK (v2.00+, 支持 0x1AA)\r\n");
		else
			uart_puts(" ?\r\n");
	} else if (r1 == 0x05u)
		uart_puts("  illegal command -> 老卡(v1.x)，走 SDv1 路径\r\n");
	else
		uart_puts("\r\n");

	/*---------------------------------------------------------------
	 * [5] CMD55 + ACMD41 循环，直到 R1=0
	 *-------------------------------------------------------------*/
	uart_puts("[5] ACMD41 loop -> ");
	n = 0;
	ok = 0;
	while (n < 64) {
		sospi_begin();
		r1 = sd_cmd_frame(55u, 0x00000000u, 0xFFu);
		sospi_end();
		if (r1 > 0x01u) {
			uart_puts("CMD55 R1=0x");
			uart_hex(r1, 2);
			uart_puts(" 异常\r\n");
			break;
		}
		sospi_begin();
		r1 = sd_cmd_frame(41u, 0x40100000u, 0xFFu);
		sospi_end();
		if (r1 == 0x00u) {
			ok = 1;
			break;
		}
		n = n + 1;
	}
	if (ok) {
		uart_puts("就绪，用了 ");
		uart_dec((unsigned int)n);
		uart_puts(" 轮\r\n");
	} else {
		uart_puts("FAIL 超时（最后一轮 R1=0x");
		uart_hex(r1, 2);
		uart_puts("）\r\n");
	}

	/*---------------------------------------------------------------
	 * [6] CMD58 (READ_OCR) -> 看 CCS 位决定寻址方式
	 *-------------------------------------------------------------*/
	uart_puts("[6] CMD58 OCR -> ");
	r1 = sd_cmd(58u, 0x00000000u, 0xFFu, extra, 4);
	uart_puts("R1=0x");
	uart_hex(r1, 2);
	if (r1 != 0xFFu) {
		uart_puts(" OCR=");
		for (i = 0; i < 4; i = i + 1) {
			uart_hex((unsigned int)extra[i], 2);
		}
		{
			unsigned int ocr = ((unsigned int)extra[0] << 24)
					 | ((unsigned int)extra[1] << 16)
					 | ((unsigned int)extra[2] <<  8)
					 |  (unsigned int)extra[3];
			if (ocr & 0x40000000u)
				uart_puts("  CCS=1 -> SDHC/SDXC，**块寻址**");
			else
				uart_puts("  CCS=0 -> SDSC，**字节寻址**（地址 = 扇区*512）");
		}
	} else {
		/* ⚠ 超时时 extra 是上一次的残留（甚至是栈垃圾），**不能拿来当 OCR**。
		 *   不加这个判断就会印出一个看似合理的假 CCS 位（实测踩过）。 */
		uart_puts("（超时，OCR 无效，不解读）");
	}
	uart_puts("\r\n");

	/*---------------------------------------------------------------
	 * [7] CMD9 (SEND_CSD) -> 16 字节 CSD
	 *-------------------------------------------------------------*/
	uart_puts("[7] CMD9 CSD -> ");
	r1 = sd_cmd(9u, 0x00000000u, 0xFFu, 0, 0);
	if (r1 == 0x00u) {
		sospi_begin();
		{
			int t = 0;
			unsigned int tok = 0xFFu;
			while (t < 100000 && tok == 0xFFu) {
				tok = sospi_xfer(0xFFu);
				t = t + 1;
			}
			if (tok == 0xFEu) {
				sospi_recv(extra, 16);	/* 只用前 16 字节里的 CSD 部分 */
				uart_puts("token ok, CSD[0..7]=");
				for (i = 0; i < 8; i = i + 1)
					uart_hex((unsigned int)extra[i], 2);
			} else {
				uart_puts("no 0xFE token");
			}
		}
		sospi_end();
	} else {
		uart_puts("R1=0x");
		uart_hex(r1, 2);
	}
	uart_puts("\r\n");

	/*---------------------------------------------------------------
	 * [8] CMD17 读 LBA 0（MBR）—— 看这张卡的"第一个分区"到底有没有
	 *-------------------------------------------------------------*/
	uart_puts("[8] CMD17 read LBA 0 (MBR) -> ");
	if (sd_read_block(0u, blk)) {
		uart_puts("ok, [0..15]=");
		for (i = 0; i < 16; i = i + 1)
			uart_hex((unsigned int)blk[i], 2);
		uart_puts("  sig=");
		uart_hex((unsigned int)blk[510], 2);
		uart_hex((unsigned int)blk[511], 2);
		/* 分区表 4 项 */
		{
			int nz = 0;
			for (i = 0x1BE; i < 0x1FE; i = i + 1)
				if (blk[i] != 0)
					nz = 1;
			if (nz)
				uart_puts("  分区表: 非空\r\n");
			else
				uart_puts("  分区表: **全 0（这张卡没有分区表）**\r\n");
		}
	} else {
		uart_puts("FAIL\r\n");
	}

	/*---------------------------------------------------------------
	 * [9] CMD17 读 LBA 2048（FAT32 引导扇区）
	 *-------------------------------------------------------------*/
	uart_puts("[9] CMD17 read LBA 2048 (FAT32 VBR) -> ");
	if (sd_read_block(2048u, blk)) {
		uart_puts("ok, [0..15]=");
		for (i = 0; i < 16; i = i + 1)
			uart_hex((unsigned int)blk[i], 2);
		uart_puts("\r\n    偏移 0x52 的 FS 类型 = ");
		for (i = 0x52; i < 0x5A; i = i + 1) {
			if (blk[i] >= 32 && blk[i] < 127)
				uart_putc((int)blk[i]);
			else
				uart_putc('.');
		}
		uart_puts("   sig=");
		uart_hex((unsigned int)blk[510], 2);
		uart_hex((unsigned int)blk[511], 2);
		uart_puts("\r\n");
	} else {
		uart_puts("FAIL\r\n");
	}

	/*---------------------------------------------------------------
	 * [10] 吞吐实测：连读 16 个扇区（8KB），用周期计数器量
	 *     这是本方案最关键的一个数 —— 直接决定 16KB 的加载时间
	 *-------------------------------------------------------------*/
	uart_puts("[10] throughput: 读 16 个扇区 (8KB)...\r\n");
	c0 = cyc_now();
	n = 0;
	for (i = 0; i < 16; i = i + 1) {
		if (sd_read_block(2048u + (unsigned int)i, blk))
			n = n + 1;
	}
	c1 = cyc_now();
	cyc = c0 - c1;					/* 拍数（32 位回绕在这里是对的） */
	uart_puts("    成功 ");
	uart_dec((unsigned int)n);
	uart_puts("/16 个扇区，用了 ");
	uart_dec(cyc);
	uart_puts(" 拍\r\n");
	if (n == 0) {
		/* ⚠ 一个都没成功时这个数在测**超时路径**，不是吞吐，别拿它当依据 */
		uart_puts("    ⚠ 0 个成功 —— 上面那些拍数量的是失败重试的超时路径，"
			  "不是吞吐（卡没响应）\r\n");
	} else if (n == 16) {
		/* 16*512 = 8192 字节，除 8192 就是右移 13 位。
		 * ⚠ 这里**故意不用 `/`**：默认构建会把乘除单元裁掉（alu.v 的
		 *   ifdef USE_MULDIV），虽然本板比特流带 USE_MULDIV，但别依赖它。 */
		uart_puts("    约 ");
		uart_dec(cyc >> 13);
		uart_puts(" 拍/字节；16KB 约 ");
		uart_dec(cyc << 1);
		uart_puts(" 拍\r\n");
		uart_puts("    （@27MHz：拍数 / 27000000 就是秒）\r\n");
	} else {
		uart_puts("    （部分扇区失败，不做换算）\r\n");
	}

	sospi_end();
	uart_puts("\r\n=== done ===\r\n");
	while (1) {
	}
	return 0;
}
