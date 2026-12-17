
#ifndef SOFT_SPI_H
#define SOFT_SPI_H

/* 可配置项 */
#ifndef SOSPI_GPIO_ODR
#define SOSPI_GPIO_ODR (*(volatile unsigned int *)(-0x7F8))	/* 0xFFFF_F808 = GPIO P1 ODR */
#endif
#ifndef SOSPI_GPIO_IDR
#define SOSPI_GPIO_IDR (*(volatile unsigned int *)(-0x7F4))	/* 0xFFFF_F80C = GPIO P1 IDR */
#endif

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

#ifndef SOSPI_EXTRA_HIGH
#define SOSPI_EXTRA_HIGH 0u
#endif

static unsigned int sospi_miso_m = 1u << SOSPI_MISO_BIT;
static unsigned int sospi_mosi_m = 1u << SOSPI_MOSI_BIT;
static unsigned int sospi_sck_m  = 1u << SOSPI_SCK_BIT;
static unsigned int sospi_cs_m   = 1u << SOSPI_CS_BIT;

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

static void sospi_settle(void)
{
	volatile unsigned int i;
	for (i = 0; i < 400u; i = i + 1) {
	}
}

/* 位级 */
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

/* 片选 */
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

static void sospi_init(void)
{
	sospi_odr = sospi_odr | sospi_cs_m;	/* CS = 1 = 释放 */
	sospi_sck_idle();
	sospi_commit();
	sospi_clocks(10);
}

#endif /* SOFT_SPI_H */
