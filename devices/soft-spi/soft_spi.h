/*=============================================================================
 * soft_spi.h -- 软件位翻转 SPI 主机（GPIO 准双向口）
 *
 *   #define SOSPI_MISO_BIT 2
 *   #define SOSPI_MOSI_BIT 3
 *   #define SOSPI_SCK_BIT  4
 *   #define SOSPI_CS_BIT   5
 *   #include "soft_spi.h"
 *
 * 定位
 * ----
 *   一个不依赖任何硬件 SPI 外设的 **bit-bang 主机**：CPU 直接翻 GPIO 的
 *   ODR/IDR，按 SPI 时序把字节一位一位送出去/收回来。第一份用户是
 *   `devices/sd-spi/sd_probe.c`（SPI 模式探 TF 卡）。
 *
 *   和 `devices/soft-i2c/soft_i2c.h` 是同一套路：C 工具链一次只编一个源文件
 *   （cproc -> qbe -> 汇编器），所以库以 **static 函数**放在头里，#include 用。
 *
 * 速率（实测口径，见本仓库 doc/dma-design.md §9.5）
 * ------------------------------------------------
 *   本 SoC 是微码 CPU：**每条单微步指令恰好 9 拍，其中 8 拍是取指**。
 *   所以"快不快"完全由 **执行了多少条指令** 决定：
 *
 *       bytes/s ≈ 27e6 / (9 × 每字节指令数)
 *
 *   本实现约 12~16 条指令/位 -> ~100~130 条/字节 -> **~23~30 KB/s**，
 *   16 KB 大约 **0.6 秒**。（对比：115200 串口传 16KB 要 1.4 秒。）
 *   ⚠ 想要更快就**减少指令条数**，不是"改分频"——这里没有分频。
 *     真正要提速时把这个循环手写成 .s 是最划算的一步。
 *
 * 电气前提（很重要）—— 和 I2C 相反，这里是 **坑**
 * ----------------------------------------------------------------
 *   本 SoC 的 GPIO 是准双向口（devices/gpio_reg.v）：
 *       写 0 = 强拉低；写 1 = 释放（高阻）
 *
 *   I2C 天生开漏，"发 1 = 释放"正好对；**但 SPI 的 SCK/MOSI/CS 是推挽信号**：
 *   写 1 时引脚悬空，如果没有上拉，从机**根本看不到高电平**。
 *
 *   ⚠ 本库现在的用法是**板载 TF 卡槽**（GPIO P1）：卡槽的 CLK 那根板上只串了
 *     22R、**没有上拉**，所以 tops/dbg/dbg.cst 里 gpio1[0]（SCK）特意写成
 *     PULL_MODE=UP；CMD/D0/D1/D2/D3 板上各有 10K 上拉，是 PULL_MODE=NONE。
 *     也就是说：SCK 靠内部上拉，其余几根靠板上。
 *     （更早那版是"外接模块，三根都得外部上拉"；那段前提仍适用于外接场景。）
 *
 *   ⚠ 特别注意 **SCK 没有上拉就完全没法用**：SD 规范里 CLK 是主机推挽驱动的，
 *     卡内部**不会**给 CLK 上拉（CMD/DAT0 卡内部通常有弱上拉，所以那两根可能
 *     侥幸能跑）。MISO 是输入，不需要上拉。
 *
 *   上电后先调 sospi_lines_ok() —— 它把输出脚释放再读回，**能直接告出哪根
 *   没有上拉**。
 *
 * 模式（CPOL/CPHA）
 * ----------------
 *   默认 **模式 0（CPOL=0, CPHA=0）** —— SD 卡的 SPI 模式就是它。
 *   本实现的结构对模式 0 和模式 3 都对（都是"SCK 低时摆 MOSI，上升沿采样"），
 *   差别只在空闲电平，所以模式 3 只需 #define SOSPI_CPOL 1。
 *   模式 1/2（下降沿采样）没有实现 —— 本仓库暂时用不到，要用请照下面位循环改。
 *
 * 配置（在 #include 之前 #define，都有默认值）
 * ------------------------------------------
 *   SOSPI_GPIO_ODR / SOSPI_GPIO_IDR   GPIO 两个寄存器（默认 0xFFFF_F800/F804）
 *   SOSPI_MISO_BIT / MOSI_BIT / SCK_BIT / CS_BIT   引脚位号（默认 2/3/4/5）
 *   SOSPI_CPOL                        空闲时钟电平（默认 0）
 *   SOSPI_DLY                         每个半周期额外空转圈数（默认 0 = 最快）
 *
 *   位号也可以用 sospi_config() 在运行期改（排查接线用）。
 *
 * 用法
 * ----
 *   sospi_init();                       // CS 释放、SCK 空闲、灌 80 个时钟
 *   if (!sospi_lines_ok()) ...          // 先确认三根输出脚能拉高
 *   sospi_begin();                      // CS 拉低
 *   sospi_xfer(0x40);                   // 收发一个字节
 *   sospi_end();                        // CS 释放
 *===========================================================================*/

#ifndef SOFT_SPI_H
#define SOFT_SPI_H

/*----------------------------------------------------------------------------
 * 可配置项
 *--------------------------------------------------------------------------*/
#ifndef SOSPI_GPIO_ODR
#define SOSPI_GPIO_ODR (*(volatile unsigned int *)(-0x7F8))	/* 0xFFFF_F808 = GPIO P1 ODR */
#endif
#ifndef SOSPI_GPIO_IDR
#define SOSPI_GPIO_IDR (*(volatile unsigned int *)(-0x7F4))	/* 0xFFFF_F80C = GPIO P1 IDR */
#endif

/* 本板接线：TF 卡走**板载卡槽**，接在 GPIO 的第二口 P1 上
 * （tops/dbg/dbg.cst 的引脚号；完整映射见 devices/sd-spi/sd_pins.h）：
 *   P1[0] = pin 83 -> SCK   （SDIO_CLK）★板上没上拉，必须 PULL_MODE=UP
 *   P1[1] = pin 82 -> MOSI  （SDIO_CMD）
 *   P1[2] = pin 84 -> MISO  （SDIO_D0）
 *   P1[3] = pin 81 -> CS    （SDIO_D3）                                      */
#ifndef SOSPI_MISO_BIT
#define SOSPI_MISO_BIT 2
#endif
#ifndef SOSPI_MOSI_BIT
#define SOSPI_MOSI_BIT 1
#endif
#ifndef SOSPI_SCK_BIT
#define SOSPI_SCK_BIT 0
#endif
#ifndef SOSPI_CS_BIT
#define SOSPI_CS_BIT 3
#endif

#ifndef SOSPI_CPOL
#define SOSPI_CPOL 0
#endif
#ifndef SOSPI_DLY
#define SOSPI_DLY 0
#endif

/* 除 MISO/MOSI/SCK/CS 之外，还要**一直保持释放（= 高，交给板外/板上拉）**的位
 * （按 ODR 位号拼掩码）。板载卡槽用得上：P1[4]=SDIO_D1、P1[5]=SDIO_D2 ——
 * SPI 模式不用它们，但 SD 规范要求保持高；不放进这个掩码，ODR1 的复位值 0
 * 就会一直把这两根强拉低，和卡/板上拉打架。
 * 默认 0 = 没有这种脚（之前外接模块那套就是）。 */
#ifndef SOSPI_EXTRA_HIGH
#define SOSPI_EXTRA_HIGH 0u
#endif

/*----------------------------------------------------------------------------
 * 运行期状态
 *
 *   掩码（不是位号）缓存起来：位循环里每次现算 `1u << bit` 太贵。
 *   ODR 也存一份影子 —— 位循环里绝不能去读 MMIO 的 ODR 做读改写。
 *--------------------------------------------------------------------------*/
static unsigned int sospi_miso_m = 1u << SOSPI_MISO_BIT;
static unsigned int sospi_mosi_m = 1u << SOSPI_MOSI_BIT;
static unsigned int sospi_sck_m  = 1u << SOSPI_SCK_BIT;
static unsigned int sospi_cs_m   = 1u << SOSPI_CS_BIT;

/* ODR 影子。
 *
 * ⚠⚠ **MISO 那一位必须一直是 1（释放）** —— 这是本库最容易踩、而且现象最难
 *     往这儿想的一个坑（实测栽过一次）：
 *       准双向口 **写 0 = 强拉低**。MISO 是**输入**脚，如果我们把它那一位
 *       写成 0，FPGA 就把整根 MISO 线**死死按在地上**，于是不管从机怎么努力
 *       驱动，CPU 读回来永远是 0x00 —— 看起来像"卡不应答"，其实是自己在压线。
 *     初值就给 1；sospi_config() / sospi_init() 里也会重新置 1。
 *     MOSI/SCK 也先给"释放"，CS 先给"释放"（取消选中）。 */
static unsigned int sospi_odr =
	(1u << SOSPI_MISO_BIT) | (1u << SOSPI_MOSI_BIT) | (1u << SOSPI_CS_BIT)
	| (SOSPI_CPOL ? (1u << SOSPI_SCK_BIT) : 0u)
	| (unsigned int)SOSPI_EXTRA_HIGH;

static unsigned int sospi_dly_n  = SOSPI_DLY;	/* 半周期额外空转圈数（可运行期改） */

/* 把影子写进硬件。位循环里只在"电平需要变"的拍调，不做无用写。 */
static void sospi_commit(void)
{
	SOSPI_GPIO_ODR = sospi_odr;
}

/* 改延时（运行期）。0 = 最快（~150kHz）；想降到几 kHz 就给它几百。
 * 排查信号完整性（线长/容性负载/上拉太弱）时**先把时钟降下来看**。 */
static void sospi_set_dly(unsigned int n)
{
	sospi_dly_n = n;
}

/* 改引脚。排查接线（遍历引脚组合）就靠它。
 * ⚠ 改完必须把影子按新引脚重算，尤其 MISO 要释放（见上面那段）。 */
static void sospi_config(int miso_bit, int mosi_bit, int sck_bit, int cs_bit)
{
	sospi_miso_m = 1u << miso_bit;
	sospi_mosi_m = 1u << mosi_bit;
	sospi_sck_m  = 1u << sck_bit;
	sospi_cs_m   = 1u << cs_bit;
	sospi_odr = sospi_miso_m | sospi_mosi_m | sospi_cs_m
		  | (SOSPI_CPOL ? sospi_sck_m : 0u)
		  | (unsigned int)SOSPI_EXTRA_HIGH;
	sospi_commit();
}

static void sospi_dly(void)
{
	volatile unsigned int i;
	for (i = 0; i < sospi_dly_n; i = i + 1) {
	}
}

/* 固定等一段时间（**不受 sospi_dly_n 影响**）。
 * 用在 sospi_lines() 里：gpio_reg.v 的 IDR 是**两级同步**的，写完之后
 * 必须等够两个时钟以上才能读，否则读到的是旧值 —— 这个坑实测踩过：
 * SOSPI_DLY=0 时 sospi_dly() 几乎不花时间，导致"全释放"后立刻读 IDR
 * 拿到的是上一次的状态，线自检结果时对时错。 */
static void sospi_settle(void)
{
	volatile unsigned int i;
	for (i = 0; i < 400u; i = i + 1) {
	}
}

/*----------------------------------------------------------------------------
 * 位级
 *--------------------------------------------------------------------------*/
/* SCK 空闲电平（模式 0 = 0，模式 3 = 1） */
static void sospi_sck_idle(void)
{
	if (SOSPI_CPOL)
		sospi_odr = sospi_odr | sospi_sck_m;
	else
		sospi_odr = sospi_odr & ~sospi_sck_m;
	sospi_commit();
}

static void sospi_sck(int v)
{
	if (v)
		sospi_odr = sospi_odr | sospi_sck_m;
	else
		sospi_odr = sospi_odr & ~sospi_sck_m;
	sospi_commit();
}

static void sospi_mosi(int v)
{
	if (v)
		sospi_odr = sospi_odr | sospi_mosi_m;
	else
		sospi_odr = sospi_odr & ~sospi_mosi_m;
	sospi_commit();
}

static int sospi_miso_get(void)
{
	return (SOSPI_GPIO_IDR & sospi_miso_m) ? 1 : 0;
}

/*----------------------------------------------------------------------------
 * 线电平自检 —— **上电第一件事就该调它**
 *
 *   准双向口写 1 = 高阻，所以"写 1 之后读回 0"只有一个解释：**没有上拉**
 *   （或线被短路到地）。
 *
 *   mask 的位含义：bit0=MISO bit1=MOSI bit2=SCK bit3=CS
 *   返回 1 = 三根**输出**脚(MOSI/SCK/CS)都能拉高（MISO 是输入不参与判定）。
 *--------------------------------------------------------------------------*/
static unsigned int sospi_lines(void)
{
	unsigned int m = 0;
	int i;

	/* 全部释放（写 1），等电平稳定 */
	sospi_odr = sospi_odr | sospi_miso_m | sospi_mosi_m | sospi_sck_m | sospi_cs_m;
	sospi_commit();
	sospi_settle();
	sospi_settle();

	if (SOSPI_GPIO_IDR & sospi_miso_m) m = m | 1u;
	if (SOSPI_GPIO_IDR & sospi_mosi_m) m = m | 2u;
	if (SOSPI_GPIO_IDR & sospi_sck_m)  m = m | 4u;
	if (SOSPI_GPIO_IDR & sospi_cs_m)   m = m | 8u;

	/* 再从"强拉低"那一侧验一次：写 0 必须读回 0（证明脚没断、没接反）。
	 * ⚠ SCK 拉低是**故意**的（CPOL=0 的空闲电平就低），这里只是顺便确认
	 *   强低管得住脚。 */
	sospi_odr = sospi_odr & ~(sospi_mosi_m | sospi_sck_m | sospi_cs_m);
	sospi_commit();
	sospi_settle();
	sospi_settle();
	if (SOSPI_GPIO_IDR & sospi_mosi_m) m = m | 0x10u;
	if (SOSPI_GPIO_IDR & sospi_sck_m)  m = m | 0x20u;
	if (SOSPI_GPIO_IDR & sospi_cs_m)   m = m | 0x40u;

	/* 收尾：回到"CS 释放、SCK 空闲"（顺便清掉上面那次强拉低） */
	sospi_odr = sospi_odr | sospi_cs_m;
	sospi_sck_idle();
	sospi_odr = sospi_odr | sospi_mosi_m;
	sospi_commit();
	return m;
}

/* 判定：**入参用 sospi_lines() 的返回值**。
 * ⚠ 不要在内部再调一次 sospi_lines() —— 实测那样会时对时错：第二次调用
 *   恰好赶上卡在某根线上驱动，强拉低读回来是 1，就会被误判成"缺上拉"。 */
static int sospi_lines_ok(unsigned int m)
{
	/* bit1/bit2/bit3（MOSI/SCK/CS 能拉高）必须都置位 */
	if ((m & 0x0Eu) != 0x0Eu)
		return 0;
	/* bit4/5/6（强拉低却读回 1）都不该置位 —— 注意：这**也可能是卡在驱动**
	 * 那根线（我们强低和卡的推挽在打架），不一定是我们自己的问题。 */
	if (m & 0x70u)
		return 0;
	return 1;
}

/*----------------------------------------------------------------------------
 * 片选
 *--------------------------------------------------------------------------*/
static void sospi_begin(void)
{
	sospi_odr = sospi_odr & ~sospi_cs_m;	/* CS = 0 = 强拉低（选中） */
	sospi_commit();
	sospi_dly();
}

static void sospi_end(void)
{
	sospi_odr = sospi_odr | sospi_cs_m;	/* CS = 1 = 释放（取消） */
	sospi_commit();
	sospi_dly();
}

/*----------------------------------------------------------------------------
 * 字节收发（全双工）
 *
 *   模式 0 的位序（和 LiteX sd_phy.v 的边沿一致，实物验过）：
 *     ① SCK 低电平期间摆好 MOSI
 *     ② 抬 SCK —— 从机在这个**上升沿**采样 MOSI
 *     ③ 读 MISO —— 从机在上一个**下降沿**已经把它驱稳了
 *     ④ （下一拍的①）落 SCK —— 从机在这个下降沿驱动下一位
 *
 *   ⚠ 每个 sospi_commit() 之间隔着一条 store 指令（~12 拍 ≈ 440ns），
 *     所以 ①②③ 之间自然有足够建立时间；要更慢就调 SOSPI_DLY。
 *--------------------------------------------------------------------------*/
static unsigned int sospi_xfer(unsigned int b)
{
	unsigned int rx = 0;
	unsigned int o = sospi_odr;
	int i;

	for (i = 7; i >= 0; i = i - 1) {
		/* ① 摆 MOSI（SCK 此时是低/空闲） */
		if ((b >> i) & 1u)
			o = o | sospi_mosi_m;
		else
			o = o & ~sospi_mosi_m;
		sospi_odr = o;
		SOSPI_GPIO_ODR = o;

		/* ② 抬 SCK = 采样沿 */
		SOSPI_GPIO_ODR = o | sospi_sck_m;

		/* ③ 采 MISO */
		if (SOSPI_GPIO_IDR & sospi_miso_m)
			rx = rx | (1u << i);

		/* ④ 落 SCK，成为下一拍的起点 */
		SOSPI_GPIO_ODR = o;

		sospi_dly();
	}
	sospi_sck_idle();
	return rx;
}

/* 发送 n 个字节，丢掉收到的（灌 dummy 时钟 / 发命令用） */
static void sospi_send(unsigned char *buf, int n)
{
	int i;

	for (i = 0; i < n; i = i + 1)
		sospi_xfer((unsigned int)buf[i]);
}

/* 连收 n 个字节（MOSI 全 1） */
static void sospi_recv(unsigned char *buf, int n)
{
	int i;

	for (i = 0; i < n; i = i + 1)
		buf[i] = (unsigned char)(sospi_xfer(0xFFu) & 0xFFu);
}

/* 灌 n 个字节的时钟（CS 状态不变） */
static void sospi_clocks(int n)
{
	int i;

	for (i = 0; i < n; i = i + 1)
		sospi_xfer(0xFFu);
}

/*----------------------------------------------------------------------------
 * 上电初始化
 *   CS 释放 + SCK 空闲；SD 卡要求上电后至少 74 个时钟（CS 高）才发 CMD0，
 *   这里给 10 个字节 = 80 个时钟。
 *--------------------------------------------------------------------------*/
static void sospi_init(void)
{
	sospi_odr = sospi_odr | sospi_cs_m;	/* CS = 1 = 释放 */
	sospi_sck_idle();
	sospi_commit();
	sospi_clocks(10);
}

#endif /* SOFT_SPI_H */
