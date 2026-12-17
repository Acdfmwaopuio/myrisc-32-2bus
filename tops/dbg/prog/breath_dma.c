
/* MMIO：新内存图下 r0 + 负立即数直达，所以直接写成负数常量 */
#define DMA_BASE  ((volatile unsigned int *)(-0x400))	/* 0xFFFF_FC00 */
#define BCTL_BASE ((volatile unsigned int *)(-0x3E0))	/* 0xFFFF_FC20 */
#define GPIO_BASE ((volatile unsigned int *)(-0x800))	/* 0xFFFF_F800 */
/* gpio 现在是 8 位准双向口，寄存器按字寻址：0=ODR(写 0 强拉低/写 1 释放) 1=IDR */
#define GPIO_IDR  1

/* dma_ctrl 寄存器偏移（块内字节偏移 [4:2]，按字寻址就是 0..6） */
#define R_SRC  0
#define R_DST  1
#define R_LEN  2
#define R_CTL  3
#define R_STAT 4
#define R_SINC 5
#define R_DINC 6

/* bus_ctrl_reg：OWN 和 PERR */
#define R_OWN  0
#define R_PERR 1

#define PAT  ((volatile unsigned char *)0x4000)

/* 结果块：block0 里一段没人用的地方（程序在 0x0000-0x02xx，栈顶 0x4000 向下长）*/
#define RES     ((volatile unsigned int *)0x0F00)
#define RES_MAGIC    0
#define RES_VERDICT  1
#define RES_BREATHS  2
#define RES_PASSES   3
#define RES_PEXP     4
#define RES_SPIN     5
#define RES_SPMIN    6
#define RES_SPMAX    7
#define RES_PERR     8
#define RES_STAT     9
#define RES_OWNV     10
#define RES_IDR1     11
#define RES_IDR0     12
#define RES_BADREG   13
#define RES_FAILDUTY 14
#define RES_LEVELS   15
#define RES_N        16

#define MAGIC 0x42525448u		/* 'BRTH' */

#ifndef SLOTS
#define SLOTS     256
#endif
#ifndef DUTY_STEP
#define DUTY_STEP 4
#endif

/* 每级亮度保持多少个 PWM 周期。125 × SLOTS × ~6.75 拍 ÷ 13.5MHz ≈ 16ms，
 * 一轮呼吸（63 升 + 63 降 + 一次全灭）≈ 2.1 秒。 */
#ifndef HOLD
#define HOLD 125
#endif

/* 呼吸谷底多停一会儿，看起来像"呼吸"而不是"锯齿" */
#define DARK_HOLD (HOLD * 4)

/* own[1]=data1 | own[7]=gpio —— 两块**必须一起**给 */
#define OWN_DMA 0x82u

/* 等一圈 done 的轮询上限。正常一圈 ≈ SLOTS×6.75 拍，每次轮询约 3~10 拍，
 * 所以正常圈数 ≈ SLOTS 量级；给 400× 余量，超了就是 DMA 真卡了。 */
#define SPIN_LIMIT (SLOTS * 400u)

/* 全局运行状态（写成静态的，免得占栈 —— 栈只有 16K 而且是向下长） */
static unsigned int g_passes;		/* 累计数出来的 DMA 圈数 */
static unsigned int g_spin_min, g_spin_max, g_spin_last;
static unsigned int g_levels;		/* 本轮呼吸走过的亮度级数 */
static unsigned int g_breaths;
static unsigned int g_duty;		/* 当前亮度（槽数） */
static unsigned int g_pmark;		/* 本轮呼吸开始时的累计圈数 */

static void res_flush(void)
{
	RES[RES_MAGIC]    = MAGIC;
	RES[RES_PASSES]   = g_passes;
	RES[RES_PEXP]     = (SLOTS / DUTY_STEP - 1) * 2 * HOLD + DARK_HOLD;
	RES[RES_SPIN]     = g_spin_last;
	RES[RES_SPMIN]    = (g_spin_min == 0xFFFFFFFFu) ? 0u : g_spin_min;
	RES[RES_SPMAX]    = g_spin_max;
	RES[RES_BREATHS]  = g_breaths;
	RES[RES_LEVELS]   = g_levels;
	RES[RES_FAILDUTY] = g_duty;
	RES[RES_STAT]     = DMA_BASE[R_STAT];
	RES[RES_PERR]     = BCTL_BASE[R_PERR];
	RES[RES_OWNV]     = BCTL_BASE[R_OWN];
}

/* 失败：记下第几步、停在什么亮度上，然后把 LED 变成快闪（和呼吸区分开） */
static void fail(unsigned int step)
{
	unsigned int i, k;

	RES[RES_VERDICT] = step;
	res_flush();

	/* 先把所有权拿回来，否则 LED 不归 CPU 管 */
	DMA_BASE[R_CTL] = 0;
	for (i = 0; i < 1000u; i = i + 1) {
		if ((DMA_BASE[R_STAT] & 1u) == 0) break;
	}
	BCTL_BASE[R_OWN] = 0;

	for (;;) {
		/* 快闪：一亮一灭约几毫秒，一眼就和呼吸区分开 */
		GPIO_BASE[0] = 1;
		for (k = 0; k < 4000u; k = k + 1) { }
		GPIO_BASE[0] = 0;
		for (k = 0; k < 4000u; k = k + 1) { }
	}
}

static void pat_fill(unsigned int duty)
{
	unsigned int i;

	for (i = 0; i < SLOTS; i = i + 1)
		PAT[i] = (i < duty) ? 1 : 0;
}

static void dma_stop(void)
{
	unsigned int i;

	DMA_BASE[R_CTL] = 0;			/* en=0：中止 */
	for (i = 0; i < SPIN_LIMIT; i = i + 1) {
		if ((DMA_BASE[R_STAT] & 1u) == 0) break;
	}
	if (i >= SPIN_LIMIT) fail(1);		/* busy 落不下来 */

	BCTL_BASE[R_OWN] = 0;			/* data1 + gpio 都收回 */
	GPIO_BASE[0] = 0;			/* 停机期间确定灭灯 */
}

static void dma_cfg(unsigned int cyclic)
{
	DMA_BASE[R_SRC]  = 0x4000u;		/* data1 头部 */
	DMA_BASE[R_DST]  = 0xFFFFF800u;		/* GPIO 的 ODR */
	DMA_BASE[R_LEN]  = SLOTS;		/* 一圈 SLOTS 次 */
	DMA_BASE[R_SINC] = 1;			/* 每次 +1 字节 */
	DMA_BASE[R_DINC] = 0;			/* 目标地址不动 */
	BCTL_BASE[R_OWN] = OWN_DMA;		/* 交所有权：这一步之后 CPU 碰不得 data1 */
	DMA_BASE[R_CTL]  = cyclic ? 0x05u : 0x01u;	/* en | (cyclic) | width=1B */
}

static unsigned int hold(unsigned int passes)
{
	unsigned int k, i;

	for (k = 0; k < passes; k = k + 1) {
		DMA_BASE[R_STAT] = 2;		/* W1C：清 done */
		for (i = 0; i < SPIN_LIMIT; i = i + 1) {
			if (DMA_BASE[R_STAT] & 2u) break;
		}
		if (i >= SPIN_LIMIT) return 2;	/* 这一圈转不完 */

		g_spin_last = i;
		if (i < g_spin_min) g_spin_min = i;
		if (i > g_spin_max) g_spin_max = i;
		g_passes = g_passes + 1;
	}
	if (DMA_BASE[R_STAT] & 4u) return 3;	/* STAT.err */
	return 0;
}

/* 换一级亮度：停 -> 重填 -> 再跑。返回 0 表示这级顺利走完。 */
static unsigned int set_level(unsigned int duty, unsigned int passes)
{
	unsigned int r;

	dma_stop();
	pat_fill(duty);
	dma_cfg(1);
	r = hold(passes);
	if (r != 0) return r;
	if (BCTL_BASE[R_PERR] & 0x8000u) return 4;	/* PERR.valid：交接撞车 */
	/* 每级都刷新结果块：主机随时 HALT 都能看到"跑到第几级了" */
	res_flush();
	return 0;
}

static unsigned int dma_probe_pin(unsigned int val)
{
	unsigned int i, r;

	dma_stop();
	for (i = 0; i < SLOTS; i = i + 1)
		PAT[i] = val & 1u;

	dma_cfg(0);				/* 一次性：跑完自己停 */
	for (i = 0; i < SPIN_LIMIT; i = i + 1) {
		if ((DMA_BASE[R_STAT] & 1u) == 0) break;	/* 等 busy 落 */
	}
	if (i >= SPIN_LIMIT) return 0xFFFFFFFFu;
	if (BCTL_BASE[R_PERR] & 0x8000u) return 0xFFFFFFFFu;

	BCTL_BASE[R_OWN] = 0;			/* 收权才能读 GPIO */
	/* ⚠ 读 IDR（+0x04）而不是 ODR（+0x00）：准双向口下 ODR 读回的是"我写的"，
	 *   只有 IDR 才是引脚真实电平 —— 这条探针要证的就是"引脚上真的有电平"。 */
	return GPIO_BASE[GPIO_IDR] & 1u;	/* ←── 引脚的回读值 */
}

/* dma_ctrl 的 5 个配置寄存器回读比对（抓"写进去没生效"那一类） */
static unsigned int regs_ok(void)
{
	if (DMA_BASE[R_SRC]  != 0x4000u)     return 0;
	if (DMA_BASE[R_DST]  != 0xFFFFF800u) return 0;
	if (DMA_BASE[R_LEN]  != SLOTS)       return 0;
	if (DMA_BASE[R_SINC] != 1)           return 0;
	if (DMA_BASE[R_DINC] != 0)           return 0;
	return 1;
}

void main(void)
{
	unsigned int d, r, i;

	for (i = 0; i < RES_N; i = i + 1)	/* 清结果块 */
		RES[i] = 0;
	RES[RES_MAGIC] = MAGIC;
	RES[RES_VERDICT] = 0;

	g_passes = 0; g_breaths = 0; g_levels = 0; g_duty = 0; g_pmark = 0;
	g_spin_min = 0xFFFFFFFFu; g_spin_max = 0; g_spin_last = 0;

	GPIO_BASE[0] = 0;			/* 上电先灭 */

	/* 先量一次寄存器回读，再开始呼吸 */
	dma_stop();
	pat_fill(0);
	dma_cfg(1);
	RES[RES_BADREG] = regs_ok() ? 0u : 1u;
	if (RES[RES_BADREG]) fail(5);
	dma_stop();

	/* 引脚实证：DMA 写 1 读回 1、写 0 读回 0 */
	r = dma_probe_pin(1);
	RES[RES_IDR1] = r;
	if (r != 1u) fail(6);
	r = dma_probe_pin(0);
	RES[RES_IDR0] = r;
	if (r != 0u) fail(7);
	res_flush();

	for (;;) {
		g_levels = 0;
		g_pmark  = g_passes;		/* 记下本轮起点，结束时只看**增量** */

		/* 亮起来：DUTY_STEP -> SLOTS-DUTY_STEP 槽 */
		for (d = DUTY_STEP; d < SLOTS; d = d + DUTY_STEP) {
			g_duty = d;
			r = set_level(d, HOLD);
			if (r != 0) fail(r);
			g_levels = g_levels + 1;
		}

		/* 暗下去 */
		for (d = SLOTS - DUTY_STEP; d >= DUTY_STEP; d = d - DUTY_STEP) {
			g_duty = d;
			r = set_level(d, HOLD);
			if (r != 0) fail(r);
			g_levels = g_levels + 1;
		}

		/* 全灭停一下 */
		g_duty = 0;
		r = set_level(0, DARK_HOLD);
		if (r != 0) fail(r);
		g_levels = g_levels + 1;

		g_breaths = g_breaths + 1;

		/* 一轮结束：**增量**必须对得上（少转/多转都说明 done 语义坏了）*/
		res_flush();
		if (g_passes - g_pmark != RES[RES_PEXP]) fail(8);
	}
}
