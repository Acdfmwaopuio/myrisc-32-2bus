//=============================================================================
// threads/repro_sim.c —— 只给 iverilog 用的最小探针（不上板）
//
// 和 repro.c 的关系
// ----------------
//   repro.c 是**上板**那版：靠用户串口把结果打出来。
//   这一份不上板，结果直接写 RAM 里的 R[]，由 test-instr/autotest/repro_tb.v
//   读 —— 仿真里串口太慢，而且 tb 看 RAM 更准、还能留下 PC 轨迹。
//
// ⚠ 这里**完全不碰 INTR_GLOBAL_EN**（除了开头开一次）
// --------------------------------------------------
//   第一版这个文件里有一段"关中断量基准"，结果仿真直接死住：
//   `INTR_GLOBAL_EN` 是**全局**的、不跟着线程走 —— 一旦在关着中断的那几拍里
//   被定时器抢占，切过去的那个线程就带着"关中断"的状态醒过来，而且它自己
//   永远等不到下一个 tick 把它换回来。整台机器静默死掉（g_tick 冻住、PC 卡在
//   另一个线程的自旋里）。这不是 CPU 的问题，是**这个测试写法本身不安全**。
//   要基准就别关中断 —— 用"ISR 什么都不做"（isr_trivial）来量，效果一样。
//
// 量什么
// ------
//   D : isr_trivial（不换线程）跑 count_loop -> 中断本身的纯开销
//   A : 调度器 ISR 跑 busy_wait            -> 出事的那一段
//   B : 调度器 ISR 跑 count_loop           -> 同上，但能报出**真实跑了多少圈**
//   C : reg_probe（12 个魔数摊在 r4..r15）
//   E : mem_probe（计数器在内存里）
//
//   预期：D 的 done == NLOOP；A/B/E 的耗时 ≈ 2×D（另一半时间片给了 task1）。
//   **只要 done != NLOOP，就是"循环被提前打断了"的铁证** —— 这是本复现的
//   核心判据，不再靠"耗时对不对"去猜。
//=============================================================================

#include "mmio.h"

#ifndef TICK_CYCLES
#define TICK_CYCLES  200u
#endif
#ifndef NLOOP
#define NLOOP        2000u
#endif

//=============================================================================
// 线程骨架（与 repro.c 同构）
//=============================================================================
#define TASK_STACK_SZ   0x0800u
#define TASK1_STACK_TOP (STACK_TOP - TASK_STACK_SZ)
#define TASK0_STACK_TOP (TASK1_STACK_TOP - TASK_STACK_SZ)
#define CTX_WORDS       16u
#define NTASK           2u

struct ctx {
	unsigned pc;
	unsigned r1,  r2,  r3,  r4,  r5,  r6,  r7;
	unsigned r8,  r9,  r10, r11, r12, r13, r14, r15;
};

static struct ctx *tcb[NTASK];
static unsigned    cur;
static volatile unsigned g_tick;

volatile unsigned R[16];		// 结果区：tb 直接读
volatile unsigned g_snap[16];		// reg_probe 的寄存器快照
volatile unsigned g_memctr;		// mem_probe 的计数器

extern void sched_entry(void);
extern void sched_start(struct ctx *fp);
extern void reg_probe(unsigned iters, unsigned *snap);
extern void mem_probe(unsigned iters, volatile unsigned *cnt);
extern void isr_trivial(void);

struct ctx *sched_switch(struct ctx *fp)
{
	fp->pc = INTR_IRET_ADDR;

	TIMER0_STATUS = TIMER_STATUS_EXPIRED;
	INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);

	g_tick++;

	tcb[cur] = fp;
	cur ^= 1u;
	INTR_IRET_ADDR = tcb[cur]->pc;
	return tcb[cur];
}

// ---- 和 busy_wait 逐字同形的循环，但把**真实圈数**报回来 ----
//   正常应该 done == n；done 明显小于 n 就是被中断打断了。
static unsigned count_loop(unsigned n)
{
	volatile unsigned k = n;
	unsigned done = 0u;

	while (k--) {
		done = done + 1u;
	}
	return done;
}

static void busy_wait(unsigned n)
{
	volatile unsigned k = n;

	while (k--) {
	}
}

// ---- 自由计数器（TIMER1），用来量绝对拍数 ----
static void freecnt_start(void)
{
	TIMER1_LOAD  = 0xFFFFFFFFu;
	TIMER1_COUNT = 0u;
	TIMER1_CTRL  = TIMER_EN | TIMER_PERIODIC;
}
static unsigned freecnt(void) { return TIMER1_COUNT; }

static void task1(void)
{
	for (;;)
		;
}

static void task0(void)
{
	unsigned c0, c1, t0;

	INTR_GLOBAL_EN = 1u;		// ★ 全程只开这一次，之后永不动它

	// ---- D：isr_trivial（不换线程）----
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)isr_trivial;
	freecnt_start(); c0 = freecnt();
	R[0] = count_loop(NLOOP);
	c1 = freecnt();
	R[1] = c0 - c1;
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;

	// ---- A：调度器 ISR + busy_wait ----
	freecnt_start(); c0 = freecnt();
	busy_wait(NLOOP);
	c1 = freecnt();
	R[2] = c0 - c1;

	// ---- B：调度器 ISR + count_loop（能报真实圈数）----
	freecnt_start(); c0 = freecnt();
	t0 = g_tick;
	R[3] = count_loop(NLOOP);
	c1 = freecnt();
	R[4] = c0 - c1;
	R[5] = g_tick - t0;

	// ---- C：寄存器探针 ----
	reg_probe(NLOOP, (unsigned *)g_snap);

	// ---- E：内存计数器探针 ----
	freecnt_start(); c0 = freecnt();
	mem_probe(NLOOP, &g_memctr);
	c1 = freecnt();
	R[6] = c0 - c1;
	R[7] = g_memctr;

	R[15] = 0x5A5Au;		// 全部跑完的标记

	for (;;)
		;
}

static void create_task(unsigned i, void (*entry)(void), unsigned stack_top)
{
	struct ctx *f = (struct ctx *)(stack_top - sizeof *f);
	unsigned   *w = (unsigned *)f;
	unsigned    k;

	for (k = 0; k < CTX_WORDS; k++) w[k] = 0;
	f->pc = (unsigned)entry;
	f->r2 = (unsigned)f;
	tcb[i] = f;
}

int main(void)
{
	INTR_IRQS                = IRQ_ALL_BITS;
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;
	INTR_TRIG_TYPE           = 0u;
	INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);

	TIMER0_COUNT = 0u;
	TIMER0_LOAD  = TICK_CYCLES;
	TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE;

	create_task(0u, task0, TASK0_STACK_TOP);
	create_task(1u, task1, TASK1_STACK_TOP);

	cur            = 0u;
	INTR_IRET_ADDR = tcb[0]->pc;
	sched_start(tcb[0]);

	return 0;
}
