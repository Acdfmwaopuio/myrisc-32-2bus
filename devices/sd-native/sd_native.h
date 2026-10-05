/*=============================================================================
 * sd_native.h -- SD 卡的**原生模式**软件位翻转驱动（1-bit / 4-bit）
 *
 *   #include "sd_native.h"
 *   if (sd_init()) sd_read_block(lba, buf);
 *
 * 它和 sd_spi.h 是什么关系
 * ------------------------
 *   同一个卡、同一组引脚、同一份 ``fat32.h``，差别只在**协议**：
 *     sd_spi.h     SPI 模式（CMD0/8/55/41/58 + CMD17），一次一位，靠 CS 选卡
 *     sd_native.h  **原生模式**：CMD 帧 48 位、响应有 R1/R2/R3/R6/R7 五种、
 *                  没有 CS（靠 CMD3 拿到的 RCA + CMD7 选中）、数据可以走 4 位
 *
 *   接口刻意和 sd_spi.h 对齐（sd_init / sd_read_block / sd_ccs / sd_t_*），
 *   所以 ``fat32.h`` 和它上面的程序一行都不用改 —— 见 fat32.h 的说明：
 *   它只要一个 ``sd_read_block(blk, buf)``。
 *
 * 为什么值得做：4-bit 是 **11.4x**，不是 4x
 * -----------------------------------------
 *   实测（27MHz、`/tmp/sd4_timing.c`，自由运行定时器计时）：
 *
 *     SPI 版     每字节 ~6434 拍（89 条指令/位）  峰值  4.20 KB/s
 *     4-bit 版   每字节   ~565 拍（31 条指令/半字节）峰值 47.87 KB/s
 *
 *   为什么远超 4 倍：省掉的不只是"一次拿 4 位"。SPI 每一位都要摆 MOSI、
 *   拼掩码、还要调一次什么都不做的 sospi_dly()（25 条指令！），而 4-bit 的
 *   四条 DAT **全在 P1 IDR 同一个寄存器里**（D0=P1[2] D1=P1[4] D2=P1[5]
 *   D3=P1[3]），一次 `lw` 就拿到，所以是拿"SPI 的一位"换"4-bit 的一个半字节"。
 *
 *   16KB 从 3.94 秒降到 0.34 秒。
 *
 * 电气 / 时序前提
 * ---------------
 *   * 准双向口：ODR 写 0 = 强拉低，写 1 = **释放**（靠上拉）。所以"输出高"
 *     实际是"放开让别人/上拉拉高"。CLK 靠 dbg.cst 里 gpio1[0] 的 PULL_MODE=UP，
 *     其余五根靠板上 10K。27MHz 下 SCK 半周期 ~15us，上拉的上升沿完全够。
 *   * gpio_reg.v 的 IDR 是**两级同步**的，读回的是 2 个时钟前的引脚电平。
 *     这里的安全来自"数据在整个半周期里都是稳的"：我们在上升沿读，而卡的
 *     数据是在上一个下降沿摆好的（半个周期前），2 拍的滞后落在稳定窗口内，
 *     不会错位。**但如果以后把 SCK 提到几 MHz 这个前提就要重新算。**
 *   * 数据在**上升沿**采样（模式 0 的约定），和 soft_spi.h 一致。
 *
 * ⚠⚠ 用之前必须知道：**SPI 模式是"单向门"**
 * -----------------------------------------
 *   SD 卡一旦在 CS(DAT3) 拉低时收到过 CMD0，就进入 SPI 模式，并且**一直待在
 *   里面直到断电（POR）**。之后把 DAT3 拉高，它对任何命令都完全不响应 ——
 *   症状正是"CMD8 没响应、ACMD41 转满几千轮也不回"，很容易误判成接线或驱动
 *   写错（这个坑踩着过一次，靠 sd_probe.c 里那个"失败时用 SPI 反查"的诊断
 *   才认出来：卡回 R1=0x01，说明它活着、只是卡在 SPI 模式）。
 *
 *   所以：
 *     * 想用原生模式，**先给卡断电**（板载卡槽就是把卡拔出来再插回去 ——
 *       插槽的 VDD 跟着插拔通断），然后**只跑原生模式的程序**；
 *     * 中间只要跑过一次 sd_spi.h 的程序（或任何拉低 DAT3 发 CMD0 的东西），
 *       就得再拔插一次，没有软件办法回去；
 *     * 调试时别把 SPI 探针和原生模式探针交替跑 —— 那样每次都白跑一轮。
 *
 * 4-bit 数据块的帧格式（读方向）
 * ------------------------------
 *   start bit：四条 DAT 同时拉低（1 拍）
 *   数据：1024 拍，每拍 4 位，**高半字节在前** -> 512 字节
 *   收尾：CRC16 在 DAT0 上（16 拍，D1-D3 为低）+ 结束位（1 拍）
 *   之后卡需要 >= 8 拍才能接下一个命令。
 *
 * 状态：**已在板上跑通**（Tang Nano 20K / GW2AR-18，板载卡槽）
 * ------------------------------------------------------------
 *   devices/sd-native/sd_probe.c   初始化 10 步全过 + 读 LBA0/LBA2048 + 量吞吐
 *   devices/sd-native/fat_read.c   同一份 fat32.h 直接挂载并读出 README.TXT
 *
 * 实测（27MHz 直连，用户串口输出）：
 *     ACMD41 轮数=1  OCR=0xc0ff8000  CCS=1（SDHC 块寻址）  RCA=0x0001
 *     连读 32 块 = 16384 字节 / 398ms  ->  **41.2 KB/s**
 *     （SPI 版同一支程序同一个尺子：4.16 KB/s，约 10x）
 *     读 LBA2048 的 FAT32 引导扇区：跳转 EB 58 90、OEM "mkfs.fat"、
 *     偏移 82 处 "FAT32   "、510-511 处 55 AA —— 逐字节都对。
 *
 * 三个踩过的坑（都在代码里留了注释，别重犯）：
 *   1. **ACMD41 的 busy 位方向反了**：OCR bit31 是"power up status"，
 *      **置 1 = 就绪**。写成"清零算好"会第一轮就退出循环，然后拿着一个还在
 *      idle 态的卡去发 CMD2/CMD3/CMD58 —— 那几条在 idle 态全非法、一声不吭。
 *   2. **R1 的错误位在高半**：低字节的 bit5 是 APP_CMD（每条 ACMD 的响应天生
 *      带它），拿"低字节 != 0"当出错会把每条 ACMD 都判失败。
 *   3. **解半字节的移位**：P1[4]（DAT1）那条要 `>>3` 不是 `>>2`，否则 DAT1
 *      被并进 bit2、bit1 恒 0 —— 大部分字节看着对、只有某些位错，很像信号问题。
 *
 * 还没做：CMD18 多块读（去掉每块一条命令的开销）、CMD6 切 SDR25、写方向。
 *===========================================================================*/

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

/* 把 4-bit 寄存器读回的 DAT 位拼成一个半字节（顺序：D3 D2 D1 D0）。
 * 位号是交叉的（D3=P1[3] D2=P1[5] D1=P1[4] D0=P1[2]），所以每条都要单独算移位：
 *     P1[3]=0x08 -> bit3   (不用移)
 *     P1[5]=0x20 -> bit2   >>3
 *     P1[4]=0x10 -> bit1   >>3      ⚠ 两条 >>3 不是笔误：0x20>>3=0x04、0x10>>3=0x02
 *     P1[2]=0x04 -> bit0   >>2
 * ⚠⚠ 这里踩过一次：P1[4] 那条写成了 `>>2`，结果 DAT1 被并进 bit2（和 DAT2 或
 *     在一起）、bit1 恒为 0。症状是**大部分字节看着是对的**、只有某些位错
 *     （0x02 读成 0x04、0x20 读成 0x40、nibble 2/6 都读成 4），很像信号质量
 *     问题，其实是纯位打包 bug。判据：拿已知内容的扇区（FAT32 引导扇区的
 *     "FAT32" 字样、55AA）逐位反推，能得出 r1≡0、r2=d1|d2 就说明是这里。 */
#define SD_PACK_NIB(p) \
	(((p) & 0x08u) | (((p) & 0x20u) >> 3) | (((p) & 0x10u) >> 3) | (((p) & 0x04u) >> 2))

/*----------------------------------------------------------------------------
 * 跟踪量（名字沿用 sd_spi.h，打印/对比代码可以复用）
 *--------------------------------------------------------------------------*/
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

/*----------------------------------------------------------------------------
 * 位级
 *--------------------------------------------------------------------------*/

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

/*----------------------------------------------------------------------------
 * 命令帧
 *--------------------------------------------------------------------------*/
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

/* 收 48 位响应（R1/R3/R6/R7 都是这个长度）。
 * f[0..3] = 帧的 bits[39:8]，也就是**内容**：R1 是 32 位卡状态、
 * R3 是 OCR、R6 的 RCA 在 f[0..1]、R7 是 8 位命令索引 + 回显参数。
 * （这个口径和 LiteX 的响应缓冲一致：RCA = f[0]<<8 | f[1]，CCS = f[0] bit6）
 * 返回 0 = 收到；-1 = 超时（Ncr 内没等到起始位）。 */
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

/* R1 的**错误位**在 32 位卡状态的高半（bit31..bit16），低半不是错误！
 *
 *   低半（f[2]/f[3]）里放的是别的东西：
 *     bits[12:9] = CURRENT_STATE（0=idle 1=ready 2=ident 3=stby 4=tran 5=data）
 *     bit8       = READY_FOR_DATA
 *     bit7       = SWITCH_ERROR
 *     bit5       = **APP_CMD**  <- 每条 ACMD 的响应天生带它（前一条是 CMD55）
 *     bit3       = AKE_SEQ_ERROR
 *   所以"低字节非 0 就算错"是错的：它会把**每一条 ACMD 都判成失败**。
 *   （踩过一次：ACMD6 明明成功了、状态 0x00000920 里只有 APP_CMD 和
 *     READY_FOR_DATA 置位，却因为低字节 0x20 被判失败，卡在初始化最后一步。）
 *   高半（bit31..bit16）才是 OUT_OF_RANGE / ADDRESS_ERROR / WP_VIOLATION /
 *   CARD_IS_LOCKED / COM_CRC_ERROR / ILLEGAL_COMMAND / CC_ERROR / ERROR ...
 */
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

/* 发命令 + 收 48 位响应，带重试。
 *
 * 为什么要重试：卡偶尔会漏一拍（尤其刚上电，或上一条命令刚结束），LiteX 那边
 * 每个命令也重试 16 次（sdcard_send_command_retry）。不重试的话，一次瞬时抖动
 * 就让整轮初始化白跑 —— 而"白跑"在这个流程里要人**拔插一次卡**才能重来，
 * 很贵。返回 0 = 收到。 */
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

/*----------------------------------------------------------------------------
 * 初始化（SD 原生模式）
 *
 * 和 SPI 模式的关键差别，三条：
 *   1) CMD0 **没有响应**（SPI 模式回 R1=0x01）；LiteX 用的也是 RESPONSE_NONE。
 *   2) 没有 CS。选卡是靠 CMD3 拿到的 RCA + CMD7；SPI 那套"拉低 DAT3"不存在。
 *   3) 初始化走完要 ACMD6 把总线设成 4 位，之后数据才是 4 线并行。
 *--------------------------------------------------------------------------*/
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

	/* [4] ACMD41 = CMD55 + CMD41(HCS=1)，轮询到卡初始化完成。
	 *
	 * ⚠⚠ OCR 的 bit31 是 "card power up status"，**置 1 = 就绪**、
	 *    清 0 = 还在忙 —— 方向和"busy 位"这个名字给人的直觉相反。
	 *    Linux 的 `MMC_CARD_BUSY = 0x80000000`（循环到 ocr 置位）、
	 *    LiteX 的 `if (r[0] & 0x80000000) break;` 都是这个口径。
	 *
	 *    **这里踩过一次大的**：写成了"bit31 == 0 就算好"，于是第一轮就
	 *    退出循环（那份 OCR=0x40ff8000 的 bit31 本来就是 0 = 还在忙），
	 *    然后拿着一个还停在 idle 态的卡去发 CMD2/CMD3/CMD58 ——
	 *    这几条在 idle 态全都非法，卡一声不吭。现象是
	 *    "CMD8 正常、ACMD41 回了个看着很正常的 OCR、之后全超时"，
	 *    很容易误判成接线或后面几条命令的时序问题。 */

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

	/* [8] CMD58 READ_OCR -> R3，交叉核对 CCS（bit30 = 1 表示块寻址）。
	 *
	 * ⚠ 位置很讲究：**必须放在 CMD7 之后**。CMD58 在 SD 模式下的合法状态是
	 *   `stby`/`tran`，而 ACMD41 刚完成时卡还在 `ready` 态（没经过 CMD2/
	 *   CMD3、还没有 RCA）—— 那时候发 CMD58 卡**完全不响应**。
	 *   SPI 模式的状态机宽松，所以 SPI 版把 CMD58 放在 ACMD41 后面是对的；
	 *   原生模式照抄就会卡死在"CMD58 超时"（这一条是实测踩出来的：前一步
	 *   ACMD41 回 OCR=0x40ff8000 完全正常，紧接着 CMD58 就是没响应）。
	 *   CCS 的真正来源是 ACMD41 的响应（[4] 里已存），CMD58 这里只当复核。 */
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

/*----------------------------------------------------------------------------
 * 读一个块（4-bit，CMD17）
 *
 * 数据阶段是整个驱动的重点，所以这一段**不用影子、直接写常量**：
 * 每条 SDN_ODR = 常量 就一条 li + 一条 sw，循环体里不做任何地址计算。
 *--------------------------------------------------------------------------*/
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
