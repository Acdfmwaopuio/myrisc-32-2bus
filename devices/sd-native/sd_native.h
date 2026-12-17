
#ifndef SD_NATIVE_H
#define SD_NATIVE_H

#include "../sd-spi/sd_pins.h"

/* GPIO P1 的两个寄存器（和 SPI 版是同一组，见 sd_pins.h） */
#define SDN_ODR (*(volatile unsigned int *)(-0x7F8))	/* 0xFFFF_F808 */
#define SDN_IDR (*(volatile unsigned int *)(-0x7F4))	/* 0xFFFF_F80C */

/* 位掩码 */
#define SD_CLK_M (1u << SD_CLK_BIT)	/* 0x01 */
#define SD_CMD_M (1u << SD_CMD_BIT)	/* 0x02 */
#define SD_D0_M  (1u << SD_D0_BIT)	/* 0x04 */
#define SD_D3_M  (1u << SD_D3_BIT)	/* 0x08 */
#define SD_D1_M  (1u << SD_D1_BIT)	/* 0x10 */
#define SD_D2_M  (1u << SD_D2_BIT)	/* 0x20 */

/* 四条 DAT 的掩码（D0|D3|D1|D2 = 0x3C）—— 判数据起始位、收半字节都用它 */
#define SD_DAT_M (SD_D0_M | SD_D3_M | SD_D1_M | SD_D2_M)

/* ODR 的两个常用常量。写 1 = 释放，所以"高"= 全 1。
 * ⚠ 这里连 P1[7:6]（排针脚）一起写成 1（释放），别让它们悬着被拽低。 */
#define SD_ODR_REL  0xFFu	/* CLK 高 + 其余全释放 */
#define SD_ODR_CLKL 0xFEu	/* CLK 低 + 其余全释放 */

#define SD_PACK_NIB(p) \
	(((p) & 0x08u) | (((p) & 0x20u) >> 3) | (((p) & 0x10u) >> 3) | (((p) & 0x04u) >> 2))

/* 跟踪量（名字沿用 sd_spi.h，打印/对比代码可以复用） */
static unsigned int  sd_t_cmd0_r1      = 0;
static unsigned int  sd_t_cmd8_r1      = 0;
static unsigned char sd_t_cmd8_r7[4]   = {0, 0, 0, 0};
static unsigned int  sd_t_acmd41_loops = 0;
static unsigned int  sd_t_cmd58_r1     = 0;
static unsigned int  sd_t_ocr          = 0;
static unsigned int  sd_ccs            = 1;	/* 1 = 块寻址（SDHC/SDXC） */
static unsigned int  sd_t_rca          = 0;
static unsigned int  sd_t_4bit         = 0;
static unsigned int  sd_t_r1           = 0;	/* 最近一次响应的状态低字节 */
static unsigned int  sd_t_blocks       = 0;	/* 读成功的块数 */
static unsigned int  sd_t_step         = 0;	/* 初始化走到第几步（见 sd_init 里的编号）*/
static unsigned char sd_t_last[4]      = {0, 0, 0, 0};	/* 最近一次 48 位响应的内容 */
static unsigned int  sd_t_last_ok      = 0;	/* 上面那帧是真的收到了，还是超时 */
static unsigned int  sd_t_r2_poll      = 0;	/* CMD2 的 R2：等到起始位花了几个时钟 */
static unsigned int  sd_t_r2_ok        = 0;	/* CMD2 的 R2 收到没有 */
static unsigned int  sd_t_busy         = 0;	/* CMD7 之后等 DAT0 busy 结束用了几个循环 */
static unsigned int  sd_t_c55          = 0;	/* ACMD6 前面那条 CMD55 成功没有 */
static unsigned int  sd_t_st13         = 0;	/* CMD13 读回的卡状态（诊断）*/
static unsigned int  sd_t_st9          = 0;	/* ACMD6 的响应（诊断，应为 0x00000920 那种）*/
/* 逐步日志：0 = 没走到，1 = 成功，2 = 失败。下标就是 sd_init 里的步号。 */
static unsigned char sd_t_log[12]      = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};

/* ODR 影子。命令/响应阶段用；4-bit 数据阶段为了省指令直接写常量。 */
static unsigned int sd_odr = SD_ODR_REL;

/* 位级 */

/* 灌 n 个时钟（CMD/DAT 全释放 = 高） */
static void sd_clocks(unsigned int n)
{
	unsigned int i;

	for (i = 0; i < n; i = i + 1) {
		SDN_ODR = SD_ODR_REL;
		SDN_ODR = SD_ODR_CLKL;
	}
	sd_odr = SD_ODR_CLKL;
}

/* 发一个字节到 CMD（MSB 先出）。CLK 低时摆好 CMD，上升沿从机采样。 */
static void sd_tx_byte(unsigned int v)
{
	unsigned int o = sd_odr & ~SD_CLK_M;	/* 从 CLK 低开始 */
	int i;

	for (i = 7; i >= 0; i = i - 1) {
		if ((v >> i) & 1u)
			o = o | SD_CMD_M;	/* CMD = 1 = 释放（上拉为高） */
		else
			o = o & ~SD_CMD_M;	/* CMD = 0 = 强拉低 */
		SDN_ODR = o;			/* 摆 */
		SDN_ODR = o | SD_CLK_M;		/* 抬：采样沿 */
		SDN_ODR = o;			/* 落 */
	}
	sd_odr = o;
}

/* 收一位（从 CMD 线上）。上升沿采样，见文件头关于两级同步的说明。 */
static unsigned int sd_rx_bit(void)
{
	unsigned int v;

	SDN_ODR = sd_odr | SD_CLK_M;
	v = SDN_IDR;
	SDN_ODR = sd_odr & ~SD_CLK_M;
	return (v >> SD_CMD_BIT) & 1u;
}

/* 命令帧 */
/* CRC7（多项式 x^7+x^3+1 = 0x09），覆盖 cmd 字节 + 4 个 arg 字节 */
static unsigned int sd_crc7(const unsigned char *b, int n)
{
	unsigned int crc = 0, v, inb, t;
	int k, i;

	for (k = 0; k < n; k = k + 1) {
		v = b[k] & 0xFFu;
		for (i = 7; i >= 0; i = i - 1) {
			inb = (v >> i) & 1u;
			t = ((crc >> 6) & 1u) ^ inb;
			crc = (crc << 1) & 0x7Fu;
			if (t)
				crc = crc ^ 0x09u;
		}
	}
	return crc;
}

/* 发一个 48 位命令帧：0 1 cmd[5:0] arg[31:0] crc7 1 */
static void sd_cmd(unsigned int cmd, unsigned int arg)
{
	unsigned char b[5];
	unsigned int crc;

	b[0] = (unsigned char)(0x40u | (cmd & 0x3Fu));
	b[1] = (unsigned char)(arg >> 24);
	b[2] = (unsigned char)(arg >> 16);
	b[3] = (unsigned char)(arg >> 8);
	b[4] = (unsigned char)arg;
	crc = sd_crc7(b, 5);

	sd_clocks(8u);			/* 命令之间至少 8 拍（Ncs） */
	sd_tx_byte(b[0]);
	sd_tx_byte(b[1]);
	sd_tx_byte(b[2]);
	sd_tx_byte(b[3]);
	sd_tx_byte(b[4]);
	sd_tx_byte((crc << 1) | 1u);
}

static int sd_resp48(unsigned char *f)
{
	unsigned int k, i, v;

	sd_t_last_ok = 0u;

	/* 起始位：卡把 CMD 拉低。Ncr 最长 8 拍，给 64 拍余量。 */
	for (k = 0; k < 64u; k = k + 1) {
		if (sd_rx_bit() == 0u)
			break;
	}
	if (k == 64u)
		return -1;

	/* 起始位已吃掉，还剩 47 位：方向(1) + 命令索引(6) + 内容(32) + CRC7(7) + 结束(1) */
	for (i = 0; i < 7u; i = i + 1)
		sd_rx_bit();
	for (i = 0; i < 4u; i = i + 1) {
		v = 0u;
		for (k = 0; k < 8u; k = k + 1)
			v = (v << 1) | sd_rx_bit();
		f[i] = (unsigned char)v;
	}
	for (i = 0; i < 8u; i = i + 1)
		sd_rx_bit();

	sd_t_last[0] = f[0];
	sd_t_last[1] = f[1];
	sd_t_last[2] = f[2];
	sd_t_last[3] = f[3];
	sd_t_last_ok = 1u;
	return 0;
}

/* 收 136 位响应（R2，CMD2/CMD9 用）。内容这里不要，收干净就行 ——
 * 不收干净，卡会以为还有时钟要发而占住 CMD 线。 */
/* R2 的等待窗口。48 位响应按 64 拍（~213us）等就够了，但 CMD2 是卡离开 idle 后
 * 的第一条命令，卡可能要花**真实时间**做内部准备，不是几个 SCK 的事，所以这里
 * 给得宽得多（4096 拍 ≈ 13ms）。 */
#ifndef SDN_R2_POLL
#define SDN_R2_POLL 4096u
#endif

static int sd_resp136(void)
{
	unsigned int k, i;

	for (k = 0; k < SDN_R2_POLL; k = k + 1) {
		if (sd_rx_bit() == 0u)
			break;
	}
	sd_t_r2_poll = k;
	if (k == SDN_R2_POLL)
		return -1;
	for (i = 0; i < 135u; i = i + 1)
		sd_rx_bit();
	return 0;
}

static int sd_r1_err(const unsigned char *f)
{
	return (f[0] != 0u) || (f[1] != 0u);
}

/* 卡状态的 CURRENT_STATE 字段（bits[12:9]），诊断用 */
static unsigned int sd_state_of(const unsigned char *f)
{
	unsigned int st = ((unsigned int)f[2] << 8) | (unsigned int)f[3];
	return (st >> 9) & 0xFu;
}

static int sd_cmd_resp(unsigned int cmd, unsigned int arg, unsigned char *f,
		       unsigned int tries)
{
	unsigned int i;

	for (i = 0; i < tries; i = i + 1) {
		sd_cmd(cmd, arg);
		if (sd_resp48(f) == 0)
			return 0;
		sd_clocks(8u);
	}
	return -1;
}

static int sd_init(void)
{
	unsigned char f[4];
	unsigned int i, k, rca, ok;

	sd_odr = SD_ODR_REL;
	SDN_ODR = SD_ODR_REL;

	/* [1] 上电：CMD/DAT 保持释放（高），灌 >= 74 个时钟 */
	sd_t_step = 1u;
	sd_clocks(80u);
	sd_t_log[1] = 1u;

	/* [2] CMD0 GO_IDLE_STATE —— 无响应，给它几个时钟消化 */
	sd_t_step = 2u;
	sd_cmd(0u, 0u);
	sd_clocks(16u);
	sd_t_cmd0_r1 = 0xFFu;		/* 无响应，占位成 0xFF 好印 */
	sd_t_log[2] = 1u;

	/* [3] CMD8 SEND_IF_COND -> R7，探 v2.00+ 和电压窗口。
	 *     v1.x 老卡不认这条，会不回或回非法命令，那就不当失败。 */
	sd_t_step = 3u;
	sd_cmd(8u, 0x000001AAu);
	if (sd_resp48(f) == 0) {
		sd_t_cmd8_r1 = f[3];
		sd_t_cmd8_r7[0] = f[0];
		sd_t_cmd8_r7[1] = f[1];
		sd_t_cmd8_r7[2] = f[2];
		sd_t_cmd8_r7[3] = f[3];
	} else {
		sd_t_cmd8_r1 = 0xFFu;
	}
	sd_t_log[3] = (sd_t_cmd8_r1 == 0xFFu) ? 2u : 1u;
	sd_clocks(8u);


	sd_t_step = 4u;
	ok = 0u;
	for (k = 0; k < 2000u; k = k + 1) {
		sd_cmd_resp(55u, 0u, f, 4u);	/* APP_CMD（RCA=0，广播）*/
		if (sd_cmd_resp(41u, 0x40FF8000u, f, 4u) == 0) {	/* HCS=1 */
			/* 顺手存 OCR 和 CCS：CCS 在这里就能定下来（bit30 = 1 表示
			 * 块寻址），不用等 CMD58 —— 而且后面 [8] 的 CMD58 是复核，
			 * 万一它没回也不影响。 */
			sd_t_ocr = ((unsigned int)f[0] << 24) | ((unsigned int)f[1] << 16)
				 | ((unsigned int)f[2] << 8) | (unsigned int)f[3];
			sd_ccs = ((unsigned int)f[0] >> 6) & 1u;
			if ((f[0] & 0x80u) != 0u) {	/* bit31 = 1 -> 初始化完成 */
				ok = 1u;
				break;
			}
		}
	}
	sd_t_acmd41_loops = k;
	sd_t_log[4] = ok ? 1u : 2u;
	if (!ok)
		return 0;

	/* [5] CMD2 ALL_SEND_CID -> R2（136 位）。内容不用，但规范的识别阶段
	 *     要走到 —— 卡要先进 ident 态，CMD3 才认。 */
	sd_t_step = 5u;
	sd_t_r2_ok = 0u;
	sd_clocks(64u);		/* 给卡留点真实时间做内部准备 */
	for (i = 0; i < 4u; i = i + 1) {	/* R2 收不干净会顶掉后面的 CMD3 */
		sd_cmd(2u, 0u);
		if (sd_resp136() == 0) {
			sd_t_r2_ok = 1u;
			break;
		}
		sd_clocks(8u);
	}
	sd_t_log[5] = sd_t_r2_ok ? 1u : 2u;

	/* [6] CMD3 SEND_RELATIVE_ADDR -> R6，RCA 在内容的高 16 位 */
	sd_t_step = 6u;
	if (sd_cmd_resp(3u, 0u, f, 8u) < 0) {
		sd_t_log[6] = 2u;
		return 0;
	}
	sd_t_log[6] = 1u;
	rca = ((((unsigned int)f[0] << 8) | (unsigned int)f[1]) & 0xFFFFu);
	sd_t_rca = rca;

	/* [7] CMD7 SELECT_CARD（R1b）—— 之后卡会在 DAT0 上压 busy */
	sd_t_step = 7u;
	if (sd_cmd_resp(7u, rca << 16, f, 8u) < 0) {
		sd_t_log[7] = 2u;
		return 0;
	}
	sd_t_log[7] = 1u;
	for (i = 0; i < 200000u; i = i + 1) {
		SDN_ODR = SD_ODR_REL;
		k = SDN_IDR;
		SDN_ODR = SD_ODR_CLKL;
		if (k & SD_D0_M)
			break;			/* DAT0 回到高 = busy 结束 */
	}
	sd_t_busy = i;

	/* 诊断：CMD13 SEND_STATUS（tran 态合法）读回卡的当前状态。
	 * 32 位状态里 bits[12:9] = CURRENT_STATE：0=idle 1=ready 2=ident
	 * 3=stby 4=tran 5=data 6=rcv 7=prg 8=dis。不是致命步骤，只记不发。 */
	if (sd_cmd_resp(13u, rca << 16, f, 4u) == 0)
		sd_t_st13 = ((unsigned int)f[0] << 24) | ((unsigned int)f[1] << 16)
			  | ((unsigned int)f[2] << 8) | (unsigned int)f[3];

	sd_t_step = 8u;
	sd_t_log[8] = (sd_cmd_resp(58u, 0u, f, 8u) == 0) ? 1u : 2u;
	if (sd_t_log[8] == 1u) {
		sd_t_cmd58_r1 = f[3];
		sd_t_ocr = ((unsigned int)f[0] << 24) | ((unsigned int)f[1] << 16)
			 | ((unsigned int)f[2] << 8) | (unsigned int)f[3];
		sd_ccs = ((unsigned int)f[0] >> 6) & 1u;
	}

	/* [9] ACMD6 SET_BUS_WIDTH = 4 位。这一步之后就换 4 线数据了。 */
	sd_t_step = 9u;
	sd_t_c55 = (sd_cmd_resp(55u, rca << 16, f, 4u) == 0) ? 1u : 0u;
	if (sd_cmd_resp(6u, 2u, f, 8u) < 0) {
		sd_t_log[9] = 2u;
		return 0;
	}
	sd_t_r1 = f[3];
	sd_t_st9 = ((unsigned int)f[0] << 24) | ((unsigned int)f[1] << 16)
		 | ((unsigned int)f[2] << 8) | (unsigned int)f[3];
	if (sd_r1_err(f)) {		/* ⚠ 只看高半，低半的 0x20 是 APP_CMD */
		sd_t_log[9] = 2u;
		return 0;
	}
	sd_t_log[9] = 1u;
	sd_t_4bit = 1u;

	/* [10] CMD16 SET_BLOCKLEN = 512。SDSC 要用；SDHC 固定 512、发了也无害
	 *      （LiteX 也是无条件发的）。 */
	sd_t_step = 10u;
	sd_cmd(16u, 512u);
	sd_resp48(f);
	sd_t_log[10] = 1u;

	return 1;
}

static int sd_read_block(unsigned int blk, unsigned char *buf)
{
	unsigned char f[4];
	unsigned int i, p, hi, lo, addr;

	/* SDSC 走字节地址，SDHC/SDXC 走块地址 */
	addr = sd_ccs ? blk : (blk << 9);

	sd_t_r1 = 0xFFu;
	sd_cmd(17u, addr);
	if (sd_resp48(f) < 0)
		return 0;
	sd_t_r1 = f[3];
	if (sd_r1_err(f))
		return 0;

	/* 等数据起始位：四条 DAT 被**同时**拉低 */
	for (i = 0; i < 400000u; i = i + 1) {
		SDN_ODR = SD_ODR_REL;
		p = SDN_IDR;
		SDN_ODR = SD_ODR_CLKL;
		if ((p & SD_DAT_M) == 0u)
			break;
	}
	if (i == 400000u)
		return 0;

	/* 1024 拍 = 512 字节，每拍 4 位，高半字节在前 */
	for (i = 0; i < 512u; i = i + 1) {
		SDN_ODR = SD_ODR_REL;
		p = SDN_IDR;
		SDN_ODR = SD_ODR_CLKL;
		hi = SD_PACK_NIB(p);

		SDN_ODR = SD_ODR_REL;
		p = SDN_IDR;
		SDN_ODR = SD_ODR_CLKL;
		lo = SD_PACK_NIB(p);

		buf[i] = (unsigned char)((hi << 4) | lo);
	}

	/* 收尾：CRC16（16 拍，只在 DAT0 上）+ 结束位（1 拍） */
	for (i = 0; i < 17u; i = i + 1) {
		SDN_ODR = SD_ODR_REL;
		SDN_ODR = SD_ODR_CLKL;
	}

	sd_t_blocks = sd_t_blocks + 1u;
	return 1;
}

#endif /* SD_NATIVE_H */
