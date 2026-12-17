
#include "mmio.h"
#include "uart.h"		// 用户串口（pin73/74，外接 USB-TTL）。基址见 mmio.h 的 UART1_BASE

/* 可调参数（仿真用 -D 覆盖，把"毫秒"压成"几百拍"） */
#ifndef TICK_CYCLES
#define TICK_CYCLES   TIMER_LOAD_1MS	// 一个时间片 = 1ms @ 27MHz
#endif
#ifndef DELAY0_LOOPS
#define DELAY0_LOOPS   250000u		// 线程 0 -> 慢
#endif
#ifndef DELAY1_LOOPS
#define DELAY1_LOOPS   500000u		// 线程 1 = 线程 0 的两倍 -> 再慢一半
#endif

#define TASK_STACK_SZ   0x0800u				// 每任务 2 KB
#define TASK1_STACK_TOP (STACK_TOP - TASK_STACK_SZ)	// 0x3800
#define TASK0_STACK_TOP (TASK1_STACK_TOP - TASK_STACK_SZ)// 0x3000
#define CTX_WORDS       16u				// 现场帧 = 16 字 = 64 字节
#define NTASK           2u

struct ctx {
	unsigned pc;					// +0x00
	unsigned r1,  r2,  r3,  r4,  r5,  r6,  r7;	// +0x04 .. +0x1C
	unsigned r8,  r9,  r10, r11, r12, r13, r14, r15;// +0x20 .. +0x3C
};

static struct ctx *tcb[NTASK];		// 存**指针**，不是副本
static unsigned    cur;			// 当前线程号（0 / 1）
static volatile unsigned g_tick;	// 时间片计数，ISR 每次 ++

// 汇编侧（threads/kernel.s）
extern void    sched_entry(void);	// 中断向量
extern void    sched_start(struct ctx *fp);

struct ctx *sched_switch(struct ctx *framep);

static volatile unsigned g_led_on[NTASK];	// 1 = 这颗灯要亮（低电平点亮）

// 每个任务**最近一次**翻转的时刻 / 距上一次翻转的间隔（单位：时间片 = 1ms）。
//   ⚠ 每个任务只写**自己那一格**，所以没有竞争。
static volatile unsigned g_prev_tick[NTASK];
static volatile unsigned g_period[NTASK];

static volatile unsigned g_uart_busy;

static void uart_line_begin(void)
{
	while (g_uart_busy)
		;
	g_uart_busy = 1u;
}

static void uart_line_end(void)
{
	g_uart_busy = 0u;
}

static void led_log(unsigned k)
{
	uart_line_begin();
	uart_dec(k);
	uart_puts(g_led_on[k] ? " on" : " off");
	uart_puts("\r\n");
	uart_line_end();
}

static void led_toggle(unsigned k)
{
	unsigned t = g_tick;

	g_period[k]    = t - g_prev_tick[k];
	g_prev_tick[k] = t;
	g_led_on[k]   ^= 1u;
	led_log(k);		// 已经在自己的时间片里了，紧接着就打
}

// 只由 task0 调用（周期/TCB 的体检信息）。
// 打的是"周期"而不是"此刻"：一眼看出两个间隔是不是 1:2。
static void uart_report(void)
{
	uart_line_begin();
	uart_puts("tick=");
	uart_dec(g_tick);
	uart_puts("  LED0 period=");
	uart_dec(g_period[0]);
	uart_puts("  LED1 period=");
	uart_dec(g_period[1]);
	uart_puts("  cur=");
	uart_dec(cur);
	uart_puts("  tcb0=");
	uart_hex((unsigned)tcb[0], 8);
	uart_puts("  tcb1=");
	uart_hex((unsigned)tcb[1], 8);
	uart_puts("\r\n");
	uart_line_end();
}

static void led_publish(void)
{
	unsigned odr = GPIO0_LED_ALL_OFF;	// 0x0F：全 1 = 全灭
	unsigned k;

	for (k = 0u; k < NTASK; k++)
		if (g_led_on[k])
			odr &= ~GPIO0_LED_BIT(k);	// 要亮 -> 把那一位清 0

	GPIO0_ODR = odr;
}

struct ctx *sched_switch(struct ctx *framep)
{
	framep->pc = INTR_IRET_ADDR;	// ★ **必须最先读**：下面要写它，写完就没了

	TIMER0_STATUS = TIMER_STATUS_EXPIRED;	// ① 撤掉电平
	INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);	// ② 清挂起位（粘滞，只有写 1 才清）

	g_tick++;
	led_publish();			// 只有这里写 ODR —— 任务不碰硬件，见上面那节

	tcb[cur] = framep;		// 记下现场（一条 sw，不是 64 字节拷贝）
	cur ^= 1u;			// round-robin（只有两个线程）
	INTR_IRET_ADDR = tcb[cur]->pc;	// 下一个线程的返回地址
	return tcb[cur];
}

/* 建线程：造一个假现场，让新线程和"被恢复的线程"走同一条恢复代码 */
static void create_task(unsigned i, void (*entry)(void), unsigned stack_top)
{
	struct ctx *f = (struct ctx *)(stack_top - sizeof *f);
	unsigned   *w = (unsigned *)f;
	unsigned    k;

	for (k = 0; k < CTX_WORDS; k++) w[k] = 0;
	f->pc = (unsigned)entry;	// 恢复时从这里写进 INTR_IRET_ADDR
	f->r2 = (unsigned)f;		// 帧的 sp 槽（只为自描述；恢复用的是 framep+64）
	tcb[i] = f;
}

static void busy_wait(unsigned n)
{
	volatile unsigned k = n;

	while (k--) {
	}
}

/* 两个线程 */
static void task0(void)				// 慢
{
	g_prev_tick[0] = g_tick;	// 免得第一次报出来的 period 是"从 0 到现在"

	for (;;) {
		led_toggle(0u);
		uart_report();		// 周期/TCB 体检；只想要 led[x] on/off 就删掉这一行
		busy_wait(DELAY0_LOOPS);
	}
}

static void task1(void)				// 快
{
	g_prev_tick[1] = g_tick;

	for (;;) {
		led_toggle(1u);
		busy_wait(DELAY1_LOOPS);
	}
}

int main(void)
{
	// 用户串口：DIV 必须写（复位值 116 是给 13.5MHz 的，本板 27MHz）
	uart_init();

	// 中断控制器
	INTR_IRQS                = IRQ_ALL_BITS;	// 清上电残留
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;	// irq0 的入口
	INTR_TRIG_TYPE           = 0u;	// 电平触发（intr_ctrl.v:179-181；
					// 与已跑通的 timer_cpu.asm:49 一致）
	INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);	// 放行定时器通道 0

	// 定时器：直接让它跑起来（IRQ 还没开，所以安全）
	TIMER0_COUNT = 0u;		// EN 0->1 且 COUNT==0 时自动装载 LOAD
	TIMER0_LOAD  = TICK_CYCLES;
	TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE;

	// 线程
	create_task(0u, task0, TASK0_STACK_TOP);
	create_task(1u, task1, TASK1_STACK_TOP);
	GPIO0_ODR = GPIO0_LED_ALL_OFF;	// 四颗灯先熄（低电平点亮 -> 写 1 是灭）

	cur            = 0u;
	INTR_IRET_ADDR = tcb[0]->pc;	// sched_start 不写它，这里写
	sched_start(tcb[0]);		// ★ 永不返回：restore 完 iret 进 task0

	return 0;			// 到不了
}
