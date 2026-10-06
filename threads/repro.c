//=============================================================================
// threads/repro.c —— 「循环不随 n 变慢」的最小复现（上板版）
//
// 现象（要复现的）
// ----------------
//   板上跑 blink2.hex 时，busy_wait(N) 的**实际耗时与 N 无关**：
//     N =   50000 -> LED0 周期 ≈ 20 个时间片
//     N =  500000 -> 还是 ≈ 20
//     N = 4000000 -> 还是 ≈ 20~40
//   同一现象在更早的 g_tick 版 delay_ticks() 上也出现过。
//
// 这个程序一次回答三个问题
// ------------------------
//   1) 中断关着时这条循环有多快？       —— 见 README 的「怎么量基准」
//      本程序**不量**它：唯一能关中断的开关是 INTR_GLOBAL_EN，而它是**全局**的、
//      不跟着线程走。在关着的那几拍里被定时器抢占，切过去的线程就带着"关中断"
//      的状态醒过来，而且永远等不到下一个 tick —— 整个系统静默死掉。
//      （这一版的第一稿就是这么写的，仿真里当场死住，见 README。）
//      所以基准改用 **isr_trivial**：中断照常进，但 ISR 什么都不做、不换线程，
//      被中断的循环拿到完整的 CPU。它跑出来的拍数就是这条循环的真速度。
//
//   2) 循环到底跑完没有？               —— count_loop() 把**真实圈数**报回来
//      这是本复现的核心判据：done != n 就是"被中断打断了"的铁证，
//      不再靠"耗时对不对"去猜。
//
//   3) 是寄存器丢还是内存丢？            —— reg_probe（r4..r15 摊魔数）、
//                                          mem_probe（计数器放内存里）
//
// 量时间的两个尺子
// ----------------
//   1) g_tick —— 定时器 ch0 的时间片。本程序把 TICK_CYCLES 压到 2700（100µs）
//      而不是 1ms：中断来得越密越容易踩到问题，也不必在板上等十几秒才出一行。
//   2) TIMER1_COUNT —— ch1 当**自由计数器**（LOAD=0xFFFFFFFF、周期、不开 IE
//      所以不产生中断）。27MHz 下一拍一个数，elapsed = COUNT_before - after。
//
// 读法
// ----
//   * D（isr_trivial）的 done 应该 == n，cyc 就是这条循环的真速度。
//   * A/B/C1/C2（调度器 ISR）的 done 也应该 == n，cyc ≈ 2×D（另一半时间片
//     分给了 task1）。
//   * **谁先 done != n，谁就是出问题的那个。**
//
// 上板：
//     bash threads/build.sh NAME=repro ASM="threads/kernel.s threads/repro_probe.s"
//     python3 threads/uartrun.py threads/build/repro.hex 20
//=============================================================================

#include "mmio.h"
#include "uart.h"

#ifndef TICK_CYCLES
#define TICK_CYCLES  2700u	// 100µs @ 27MHz —— 比 1ms 密 10 倍，见文件头
#endif
#ifndef N_SMALL
#define N_SMALL      20000u
#endif
#ifndef N_BIG
#define N_BIG        200000u
#endif

//=============================================================================
// 线程骨架（和 blink2.c 同构，只是没有 LED）
//=============================================================================
#define TASK_STACK_SZ   0x0800u
#define TASK1_STACK_TOP (STACK_TOP - TASK_STACK_SZ)		// 0x3800
#define TASK0_STACK_TOP (TASK1_STACK_TOP - TASK_STACK_SZ)	// 0x3000
#define CTX_WORDS       16u
#define NTASK           2u

struct ctx {						// 字段顺序 = kernel.s 的帧偏移表
	unsigned pc;
	unsigned r1,  r2,  r3,  r4,  r5,  r6,  r7;
	unsigned r8,  r9,  r10, r11, r12, r13, r14, r15;
};

static struct ctx *tcb[NTASK];
static unsigned    cur;
static volatile unsigned g_tick;

static unsigned g_snap[16];		// reg_probe 的寄存器快照

extern void sched_entry(void);
extern void sched_start(struct ctx *fp);
extern void reg_probe(unsigned iters, unsigned *snap);		// repro_probe.s
extern void mem_probe(unsigned iters, volatile unsigned *cnt);	// repro_probe.s
extern void mem_probe_j(unsigned iters, volatile unsigned *cnt);	// repro_probe.s
extern void isr_trivial(void);					// repro_probe.s

static volatile unsigned g_memctr;		// mem_probe 的计数器（在内存里）

// 非 static：要跨 .mo 被 kernel.s 的 `jal` 解析到（见 build.sh 的前哨）
struct ctx *sched_switch(struct ctx *framep);

//=============================================================================
// 中断返回地址的记录环
//
// 为什么要有它：`busy_wait` / `mem_probe` 会提前出来，而 `count_loop` /
// `reg_probe` 不会。两者唯一的差别在**循环收尾那一条分支**上 —— 所以最可疑
// 的就是「中断落在分支上时 iret_addr 记错了地方」（cpu_2bus_ver.v:125-129
// 专门警告过这个失败模式，run_iret_branch.sh 守它）。
//
// 这里把 ISR 每次**读到的** iret_addr 原样存下来。跑完一段循环再看这串 PC：
//   * 全落在循环体里          -> iret_addr 没问题，得往别处查
//   * 出现循环体外的地址      -> 就是它，回跳被打断到外面去了
// ISR 期间 isr_running=1 屏蔽嵌套，所以这个环不需要额外保护。
//=============================================================================
#define IRET_RING_N 8u
static volatile unsigned g_ring[IRET_RING_N];
static volatile unsigned g_ring_n;

static void ring_reset(void) { g_ring_n = 0u; }

static void ring_dump(unsigned m)
{
	unsigned k;

	uart_puts("  iret_n="); uart_dec(m);
	uart_puts(" iret_pc=");
	if (m > IRET_RING_N) m = IRET_RING_N;
	for (k = 0u; k < m; k = k + 1u) {
		uart_hex(g_ring[k], 8);
		uart_puts(" ");
	}
	uart_puts("\r\n");
}

//=============================================================================
// 调度器：清两个中断源、+1 时间片、换到另一个线程
//=============================================================================
struct ctx *sched_switch(struct ctx *fp)
{
	unsigned p = INTR_IRET_ADDR;		// ★ 必须最先读，下面要写它

	g_ring[g_ring_n & (IRET_RING_N - 1u)] = p;
	g_ring_n = g_ring_n + 1u;

	fp->pc = p;

	TIMER0_STATUS = TIMER_STATUS_EXPIRED;	// ① 先撤电平（顺序不能反）
	INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);	// ② 再清粘滞挂起位

	g_tick++;

	tcb[cur] = fp;
	cur ^= 1u;
	INTR_IRET_ADDR = tcb[cur]->pc;
	return tcb[cur];
}

//=============================================================================
// 被测的那条循环：**和 blink2.c 里逐字一样**
//=============================================================================
static void busy_wait(unsigned n)
{
	volatile unsigned k = n;

	while (k--) {
	}
}

//=============================================================================
// 同一形状的循环，但把**真实跑了多少圈**报回来
//
//   ⚠ 它是 busy_wait 加了一个计数器，不是逐字同一段代码 —— 但那正是我们要的：
//     多出来的这一条 `done = done + 1` 让"提前出来"从"看耗时猜"变成**直接读数**。
//     while (k--) 的语义：k = n..1 各跑一次，k == 0 时退出且 k 变成 0xFFFFFFFF，
//     所以正常 done == n。
//=============================================================================
static unsigned count_loop(unsigned n)
{
	volatile unsigned k = n;
	unsigned done = 0u;

	while (k--) {
		done = done + 1u;
	}
	return done;
}

//=============================================================================
// 自由计数器（ch1）
//=============================================================================
static void freecnt_start(void)
{
	TIMER1_LOAD  = 0xFFFFFFFFu;
	TIMER1_COUNT = 0u;			// EN 0->1 且 COUNT==0 -> 自动装载
	TIMER1_CTRL  = TIMER_EN | TIMER_PERIODIC;	// 无 TIMER_IE = 不产生中断
}

static unsigned freecnt(void)
{
	return TIMER1_COUNT;
}

//=============================================================================
// D：中断开着，但 ISR 换成"什么都不做的 isr_trivial"（只清中断源、不换线程）
//
//   这是"这条循环本身有多快"的基准：中断照样进，但被中断的循环拿到完整 CPU。
//   isr_trivial 不 +g_tick，所以这条看不了 tick，看自己的中断次数 nop 即可
//   （nop 的存放地址是 0x2000 那个裸字 —— 中断进来时没有参数，汇编侧只能认死
//   地址；.data 到 0x11xx 为止、任务栈从 0x2800 才起，中间是空的）。
//=============================================================================
#define ISR_NOP_CNT (*(volatile unsigned *)(0x2000u))

static void test_trivial(unsigned n)
{
	unsigned c0, c1, nop0, nop1, done, m;

	ISR_NOP_CNT = 0u;
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)isr_trivial;

	// ---- D1: count_loop ----
	freecnt_start(); c0 = freecnt();
	nop0 = ISR_NOP_CNT;
	done = count_loop(n);
	nop1 = ISR_NOP_CNT;
	c1 = freecnt();
	uart_puts("D1 cnt n=");  uart_dec(n);
	uart_puts("  done=");    uart_dec(done);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  nop=");     uart_dec(nop1 - nop0);
	uart_puts("\r\n");

	// ---- D2: busy_wait（和 blink2 逐字一样的那一段）----
	freecnt_start(); c0 = freecnt();
	nop0 = ISR_NOP_CNT;
	busy_wait(n);
	nop1 = ISR_NOP_CNT;
	c1 = freecnt();
	uart_puts("D2 bus n=");  uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  nop=");     uart_dec(nop1 - nop0);
	uart_puts("\r\n");

	// ---- D3: mem_probe ----
	g_memctr = 0u;
	freecnt_start(); c0 = freecnt();
	nop0 = ISR_NOP_CNT;
	mem_probe(n, &g_memctr);
	nop1 = ISR_NOP_CNT;
	c1 = freecnt();
	uart_puts("D3 mem n=");  uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  cnt=");     uart_dec(g_memctr);
	uart_puts("  nop=");     uart_dec(nop1 - nop0);
	uart_puts("\r\n");

	// ---- D4: reg_probe ----
	{
		unsigned k, bad = 0u;
		freecnt_start(); c0 = freecnt();
		reg_probe(n, g_snap);
		c1 = freecnt();
		for (k = 0u; k < 12u; k++)
			if (g_snap[1u + k] != (0x1004u + k)) bad |= (1u << k);
		uart_puts("D4 reg n=");  uart_dec(n);
		uart_puts("  cyc=");     uart_dec(c0 - c1);
		uart_puts("  cnt=");     uart_hex(g_snap[0], 8);
		uart_puts("  bad=");     uart_hex(bad, 3);
		uart_puts("\r\n");
	}

	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;	// 换回调度器
	m = ISR_NOP_CNT;
	uart_puts("D  nop_total="); uart_dec(m); uart_puts("\r\n");
}

//=============================================================================
// A：调度器 ISR 下跑**原版** busy_wait（就是 blink2.c 里那一段）
//=============================================================================
static void test_busy(unsigned n)
{
	unsigned c0, c1, t0, t1, m;

	freecnt_start();
	c0 = freecnt();
	t0 = g_tick;
	ring_reset();

	busy_wait(n);

	t1 = g_tick;
	c1 = freecnt();
	m = g_ring_n;			// ★ 必须在打印之前取：打印本身就是几十个时间片

	uart_puts("A busy n="); uart_dec(n);
	uart_puts("  cyc=");    uart_dec(c0 - c1);
	uart_puts("  tick=");   uart_dec(t1 - t0);
	uart_puts("\r\n");
	ring_dump(m);
}

//=============================================================================
// B：调度器 ISR 下跑 count_loop —— 直接读出真实圈数
//=============================================================================
static void test_count(unsigned n)
{
	unsigned c0, c1, t0, t1, done;

	freecnt_start();
	c0 = freecnt();
	t0 = g_tick;

	done = count_loop(n);

	t1 = g_tick;
	c1 = freecnt();

	uart_puts("B count n="); uart_dec(n);
	uart_puts("  done=");    uart_dec(done);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  tick=");    uart_dec(t1 - t0);
	uart_puts("\r\n");
}

//=============================================================================
// C1：寄存器探针（计数器在寄存器 r3 里，12 个魔数摊在 r4..r15）
//=============================================================================
static void test_reg_probe(unsigned n)
{
	unsigned k, bad = 0u, c0, c1;

	freecnt_start();
	c0 = freecnt();
	reg_probe(n, g_snap);
	c1 = freecnt();

	// snap[0] = r3（计数器，转完应该是 0）
	// snap[1+k] = r(4+k)，应该恒等于 0x1004+k
	for (k = 0u; k < 12u; k++)
		if (g_snap[1u + k] != (0x1004u + k))
			bad |= (1u << k);

	uart_puts("C1 reg n=");  uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  cnt=");     uart_hex(g_snap[0], 8);
	uart_puts("  bad=");     uart_hex(bad, 3);
	uart_puts("\r\n   r4..r15=");
	for (k = 0u; k < 12u; k = k + 1u) {
		uart_hex(g_snap[1u + k], 4);
		uart_puts(" ");
	}
	uart_puts("\r\n");
}

//=============================================================================
// C2：内存探针（计数器在内存里 —— C 版 busy_wait 的形状）
//=============================================================================
static void test_mem_probe(unsigned n)
{
	unsigned c0, c1, m;

	freecnt_start();
	c0 = freecnt();
	ring_reset();
	mem_probe(n, &g_memctr);
	c1 = freecnt();
	m = g_ring_n;

	uart_puts("C2 mem n=");  uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  cnt=");     uart_dec(g_memctr);
	uart_puts("\r\n");
	ring_dump(m);

	// C3：同一条循环，只把回边换成"beq 出去 + jal 跳回"
	//     c 坏而 j 好，就把问题锁死在条件分支的回边上。
	g_memctr = 0u;
	freecnt_start(); c0 = freecnt();
	mem_probe_j(n, &g_memctr);
	c1 = freecnt();
	uart_puts("C3 memj n="); uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  cnt=");     uart_dec(g_memctr);
	uart_puts("\r\n");
}

//=============================================================================
// 线程
//=============================================================================
static volatile unsigned g_spin1;

static void task1(void)				// 纯陪跑：让"换现场"这件事持续发生
{
	for (;;)
		g_spin1++;
}

static void task0(void)
{
	INTR_GLOBAL_EN = 1u;		// ★ 全程只开这一次，之后**永不**关它（见文件头）

	uart_puts("\r\n=== busy_wait repro (TICK_CYCLES=");
	uart_dec(TICK_CYCLES);
	uart_puts(", 27MHz) ===\r\n");

	for (;;) {
		test_trivial(N_SMALL);
		test_trivial(N_BIG);
		test_busy(N_SMALL);
		test_busy(N_BIG);
		test_count(N_SMALL);
		test_count(N_BIG);
		test_reg_probe(N_BIG);
		test_mem_probe(N_BIG);
		uart_puts("---- spin1="); uart_dec(g_spin1); uart_puts("\r\n");
	}
}

//=============================================================================
// 启动（与 blink2.c 同；唯一差别是没有 LED，所以不需要 led_publish）
//=============================================================================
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
	uart_init();

	INTR_IRQS                = IRQ_ALL_BITS;		// 清上电残留
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;
	INTR_TRIG_TYPE           = 0u;				// 电平触发
	INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);

	TIMER0_COUNT = 0u;
	TIMER0_LOAD  = TICK_CYCLES;
	TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE;

	create_task(0u, task0, TASK0_STACK_TOP);
	create_task(1u, task1, TASK1_STACK_TOP);

	ISR_NOP_CNT    = 0u;
	cur            = 0u;
	INTR_IRET_ADDR = tcb[0]->pc;
	sched_start(tcb[0]);		// 永不返回

	return 0;
}
