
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

/* 线程骨架（和 blink2.c 同构，只是没有 LED） */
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

/* 调度器：清两个中断源、+1 时间片、换到另一个线程 */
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

/* 被测的那条循环：**和 blink2.c 里逐字一样* */
static void busy_wait(unsigned n)
{
	volatile unsigned k = n;

	while (k--) {
	}
}

static unsigned count_loop(unsigned n)
{
	volatile unsigned k = n;
	unsigned done = 0u;

	while (k--) {
		done = done + 1u;
	}
	return done;
}

/* 自由计数器（ch1） */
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

#define ISR_NOP_CNT (*(volatile unsigned *)(0x2000u))

static void test_trivial(unsigned n)
{
	unsigned c0, c1, nop0, nop1, done, m;

	ISR_NOP_CNT = 0u;
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)isr_trivial;

	// D1: count_loop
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

	// D2: busy_wait（和 blink2 逐字一样的那一段）
	freecnt_start(); c0 = freecnt();
	nop0 = ISR_NOP_CNT;
	busy_wait(n);
	nop1 = ISR_NOP_CNT;
	c1 = freecnt();
	uart_puts("D2 bus n=");  uart_dec(n);
	uart_puts("  cyc=");     uart_dec(c0 - c1);
	uart_puts("  nop=");     uart_dec(nop1 - nop0);
	uart_puts("\r\n");

	// D3: mem_probe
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

	// D4: reg_probe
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

/* A：调度器 ISR 下跑**原版** busy_wait（就是 blink2.c 里那一段） */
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

/* B：调度器 ISR 下跑 count_loop —— 直接读出真实圈数 */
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

/* C1：寄存器探针（计数器在寄存器 r3 里，12 个魔数摊在 r4..r15） */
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

/* C2：内存探针（计数器在内存里 —— C 版 busy_wait 的形状） */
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

/* 线程 */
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

/* 启动（与 blink2.c 同；唯一差别是没有 LED，所以不需要 led_publish） */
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
