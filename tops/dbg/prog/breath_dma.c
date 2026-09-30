/*=============================================================================
 * breath_dma.c -- DMA 呼吸灯（自带自检结果块）
 *
 * C 程序生成波形数组，DMA 把它一位一位挪到 GPIO，LED0 一呼一吸。
 * 它**同时把自己干过的事记在 RAM 里**（0x0F00 起的结果块），主机
 * （tops/dbg/breath_check.py）下载完跑几秒、HALT、把结果块读回来断言，
 * 于是"板上自检"几秒就能出结论 —— 不需要跑几千万拍的整轮仿真。
 *
 *   python3 tops/dbg/breath_check.py                 # 板上自检（推荐）
 *   python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/breath_dma.c --secs 20
 *   bash test-instr/autotest/run_breath.sh           # 可选：短版仿真回归
 *
 * 做的事
 * ------
 *   1. CPU 在 data1（0x4000）里生成一个 **波形数组**，每个字节只用 bit0 ——
 *      也就是"一个 PWM 周期的位流"；
 *   2. 把 data1 与 gpio 的所有权交给 DMA，启动 **cyclic** 搬运：
 *      SRC=0x4000 SRC_INC=1（逐字节）DST=0xFFFF_F800（GPIO）DST_INC=0
 *      width=1 字节，LEN=SLOTS —— 一个周期 SLOTS 个槽，DMA 自己转圈重放；
 *   3. CPU 只负责节奏：等这一级亮度"呼吸够久"，收所有权、改占空比、再交出去。
 *
 * 为什么节奏必须由 CPU 管（不是偷懒，是这套硬件做不到）
 * ---------------------------------------------------
 *   DMA 的速度是**固定**的：一次传输 = 读事务 + 写事务，约 6~7 拍，
 *   没有分频、没有限速寄存器。板上 CPU 13.5MHz，约 2M 字节/秒。
 *   而 DMA 能看见的 RAM 只有 data1-4 = 16K（block0 恒 CPU，DMA 读不到），
 *   所以"一遍搬完"最长只有 16K/2M ≈ **7.3ms**。一个 2 秒的呼吸包络要是
 *   全塞进位流需要 4M 字节 —— 差三个数量级。
 *   => 位流只能负责"高频载波"（SLOTS=256 时 ≈7.8kHz PWM），包络必须由
 *      CPU 一级一级地喂。这是"没有 DMA 限速"下的必然结论，不是取巧。
 *
 * 节奏是**硬件计时**，不是软件数圈
 * --------------------------------
 *   用 `for(i=0;i<100000;i++);` 拖时间的话，呼吸周期就绑死在编译器的代码
 *   生成上了。这里改用 DMA 自己的 `STAT.done` 当节拍器：**cyclic 模式每转完
 *   一圈都会置一次 done**，于是 CPU 数"圈数"就等于数"PWM 周期数"。
 *   顺带这也是对 cyclic + done-W1C 语义的一次实战检验。
 *
 * 所有权交接（本程序唯一容易出错的地方）
 * -------------------------------------
 *   data1 与 gpio 两块**必须同时**交给 DMA（own[1] | own[7]）。只交目标的话，
 *   DMA 第一笔"读 data1"就被北桥拒（PERR），一个字节都写不出去。
 *   交接顺序：
 *     停 DMA -> 等 busy 落 -> 收 OWN -> 灭灯 -> 重填数组 -> 给 OWN -> 启动
 *   不能"一边跑一边改"（DMA 还握着 data1 时 CPU 去写会被判违规、写直接丢掉），
 *   所以每级亮度都停一次、改一次、再跑。
 *
 * 自检判据（VERDICT = 0 表示全过，非 0 = 第一次失败在第几步）
 * ---------------------------------------------------------
 *   1  停机超时（写 CTL=0 之后 busy 迟迟不落）
 *   2  等 done 超时（一圈 PWM 迟迟转不完）
 *   3  DMA 的 STAT.err 置起（被总线拒绝）
 *   4  总线控制寄存器的 PERR.valid 置起（**所有权交接撞车**，本程序最该防的）
 *   5  DMA 寄存器回读不一致（SRC/DST/LEN/CTL/SINC/DINC）
 *   6  **引脚实证**：让 DMA 只写 1，收权后读 GPIO 的 IDR 必须是 1
 *   7  **引脚实证**：让 DMA 只写 0，收权后读 GPIO 的 IDR 必须是 0
 *   8  圈数/级数对不上（DMA 少转了或者多转了）
 *
 *   第 6/7 条是整套自检里最有价值的：它走的是**真实的** DMA -> 北桥 -> GPIO
 *   引脚 -> 回读 IDR 这条完整闭环，证明"数组里的 bit0 真的到了引脚上"，
 *   而且两个电平都验了 —— 不只是"看起来在动"。
 *
 * 失败时看得见
 * ------------
 *   一旦某步失败：结果块写下 VERDICT 和出问题的亮度级，然后 LED 变成
 *   **快速闪烁**（和呼吸完全不一样），程序停在那里等主机读数。
 *===========================================================================*/

/* ---- MMIO：新内存图下 r0 + 负立即数直达，所以直接写成负数常量 ---- */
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

/* 波形数组：data1 的头部。**故意用 unsigned char**（一个字节一个槽），
 * 这样 DMA 可以用 width=1、SRC_INC=1 把它当位流搬走。
 * ⚠ 别用 int 数组再取低字节：那得 width=1 + SRC_INC=4，"每个字节只使用 bit0"
 *   就变成"每个字只使用 bit0"，位流密度差 4 倍。 */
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

/* 一个 PWM 周期的槽数（= 位流字节数，=> DMA 的 LEN）与每级亮度的步进。
 * 默认 256 / 4 = 63 级亮度（4..252 槽），载波 ≈7.8kHz。
 * 仿真里可以用 -DSLOTS=n -DDUTY_STEP=m 缩一份短版（run_breath.sh 就这么干），
 * 判据全是相对量，缩了照样成立。 */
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

/*---------------------------------------------------------------------------
 * 结果块刷新：每级亮度写一遍。这样主机**任何时候** HALT 都能读到接近实时
 * 的证据（包括"跑到第几级了"），而不是只能在程序正常结束时才拿到。
 *--------------------------------------------------------------------------*/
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

/*---------------------------------------------------------------------------
 * 失败：记下第几步、停在什么亮度上，然后把 LED 变成快闪（和呼吸区分开）
 *--------------------------------------------------------------------------*/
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

/*---------------------------------------------------------------------------
 * 生成波形数组：前 duty 个槽是 1，其余是 0
 *
 * 这是"生成波形数组"那一步，也是本程序唯一动 data1 的地方 —— 调用前必须先
 * 把所有权收回来（见 dma_stop）。
 * 用 unsigned char 下标（步长 1）：默认构建里乘除单元是裁掉的，不能用乘法。
 *--------------------------------------------------------------------------*/
static void pat_fill(unsigned int duty)
{
	unsigned int i;

	for (i = 0; i < SLOTS; i = i + 1)
		PAT[i] = (i < duty) ? 1 : 0;
}

/*---------------------------------------------------------------------------
 * 停 DMA 并把所有权收回 CPU
 *
 * 顺序不能换：
 *   1. CTL.en=0 -> 中止 cyclic（下一拍状态机回 IDLE，主机口同时撤 valid）；
 *   2. 等 busy 落 —— 保证 DMA 之后不会再发起任何事务；
 *   3. 再把 OWN 收回。**busy 还没落就收 OWN 是危险的**：DMA 手上那笔事务
 *      会突然被换主，data1 的窗口适配器正好停在 S_DONE 等 valid 撤下，而
 *      CPU 立刻又抬起了新事务的 valid —— 适配器就卡住了。
 *      （只要 OWN 的收回晚于 busy 落下，就永远撞不上这个窗口。）
 *--------------------------------------------------------------------------*/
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

/*---------------------------------------------------------------------------
 * 配置 + 启动
 *
 *   SRC_INC = 1   逐字节取（位流密度最高）
 *   DST_INC = 0   GPIO 地址不动 —— "打固定外设"的用法
 *   width   = 0   每次 1 字节（CTL[4:3]=0）
 *   cyclic  = 1   转完一圈自动重装、接着来（0 = 一次性，跑完自己停）
 *--------------------------------------------------------------------------*/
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

/*---------------------------------------------------------------------------
 * 保持当前亮度 passes 个 PWM 周期
 *
 * 节拍来自 DMA：cyclic 每结束一圈置一次 STAT.done，CPU 数圈即可。
 * **先清后等**：看到 done 一定属于这一圈，不会把上一圈遗留的当成这一圈。
 * （清与等之间跨过圈边界的话最多多等一圈：SLOTS=256 时约 128µs，
 *   相对一级 16ms 是 0.8%，对 LED 无所谓。）
 * 顺手数轮询圈数：一圈的轮询圈数应该和 SLOTS 同量级 —— 这是"DMA 真的搬了
 * 一整圈、不是立刻返回"的旁证。
 *--------------------------------------------------------------------------*/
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

/*---------------------------------------------------------------------------
 * 【引脚实证】让 DMA 跑完一整圈（一次性，非 cyclic），最后写进 GPIO 的
 * 一定是 PAT[SLOTS-1] = val。收权后读 GPIO 的 IDR —— 那是**真实的引脚电平**。
 * 返回读到的位；超时/被拒返回 0xFFFFFFFF。
 *--------------------------------------------------------------------------*/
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

	/* ---- 先量一次寄存器回读，再开始呼吸 ---- */
	dma_stop();
	pat_fill(0);
	dma_cfg(1);
	RES[RES_BADREG] = regs_ok() ? 0u : 1u;
	if (RES[RES_BADREG]) fail(5);
	dma_stop();

	/* ---- 引脚实证：DMA 写 1 读回 1、写 0 读回 0 ---- */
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
