//=============================================================================
// threads/blink2.c —— 两个线程、两颗 LED、**各自不同的间隔**闪烁
//
// 上板（不用重新综合，走主机下载覆盖 RAM）：
//     bash threads/build.sh
//     python3 tops/dbg/dbg_host.py --prog threads/build/blink2.hex --secs 30
//   预期：两颗灯以 2:1 的慢快比交替翻转，具体周期看串口上报的 period（毫秒）。
//         快慢比 = DELAY0_LOOPS : DELAY1_LOOPS。
//   验证（用户串口，pin73/74 外接 USB-TTL，115200）：
//     python3 threads/uart_watch.py        # 或者任意串口终端看 /dev/ttyUSB2
//
// 仿真（把时基压小，见 test-instr/autotest/run_blink2.sh）：
//     bash test-instr/autotest/run_blink2.sh
//
// 这份程序**一行 RTL 都没改**。用的是现成原语：
//   * intr_ctrl 的 iret_addr（INTR_IRET_ADDR）= 保存/恢复 PC
//   * iret = 跳回 + 清 isr_running（重新开中断）
//   * 定时器 ch0 周期中断 = 时间片
// 文件头的设计依据见 threads/kernel.s 与 threads/README.md。
//
// 与伪代码的差别（都是"不这样就跑不起来"的差别）
// ----------------------------------------------
//   1. save_ctx / load_ctx **不是 C 函数** —— 分别是 kernel.s 里的 save 段和
//      restore_tail。C 这边只有 sched_switch（选谁），它不碰寄存器组。
//   2. ISR 是 `void`、不吃参数：硬件是**直接跳到 isr_entry**，不传任何东西。
//      "当前是哪个线程"只能从全局 cur 拿。
//   3. ISR 里**必须清两个中断源**：INTR_IRQS（粘滞挂起位）和 TIMER0_STATUS
//      （定时器 irq = IE && EXPIRED 是电平粘滞的）。少一个就 iret 后立刻重入。
//   4. 定时器在 main 里配好**并直接跑起来**；全局中断使能既不写 main 也不写
//      task，而是由 `iret` 按 intr_ctrl 的 0x3E4 恢复（与跳回线程 PC 同一个沿）
//      —— 见 main() 上面的注释与 threads/README.md §4。
//   5. led 不能写 `~led` 整寄存器取反：LED0..3 是 ODR0[3:0]，而 ODR0[7:4]
//      是 LCD_DEN + I2S 三根线。而且这是读改写，定时器抢占会落在 lw 和 sw
//      之间，所以必须关中断。
//   6. create_task 要给**各自的栈**，并造一个假现场，让新线程和"被恢复的
//      线程"走完全同一条代码路径（kernel.s 的 restore_tail）。
//=============================================================================

#include "mmio.h"
#include "uart.h"		// 用户串口（pin73/74，外接 USB-TTL）。基址见 mmio.h 的 UART1_BASE

//=============================================================================
// 可调参数（仿真用 -D 覆盖，把"毫秒"压成"几百拍"）
//=============================================================================
#ifndef TICK_CYCLES
#define TICK_CYCLES   TIMER_LOAD_1MS	// 一个时间片 = 1ms @ 27MHz
#endif
// 两个任务的空转圈数（见 busy_wait）。**比例**决定两个灯的快慢之比。
//   ⚠ 改这两个数只影响**闪烁快慢**，不影响 2:1 这个比值。
//   ⚠ 别用"缩小时间片"来提速：ISR 每次要几百拍固定开销，时间片越小任务拿到的
//     CPU 越少，周期既不按比例缩、抖动还会变大。要整体变速就改这里。
#ifndef DELAY0_LOOPS
#define DELAY0_LOOPS   250000u		// 线程 0 -> 慢
#endif
#ifndef DELAY1_LOOPS
#define DELAY1_LOOPS   500000u		// 线程 1 = 线程 0 的两倍 -> 再慢一半
#endif

//=============================================================================
// 线程布局（这是**内存图**，不是 MMIO —— 正数地址）
//=============================================================================
//   block0 16KB：代码 + 数据从 0 往上长，栈从 STACK_TOP(0x4000) 往下长。
//   ⚠ main 的栈帧在 0x3FF0 附近而且**永不释放**（它最后调 sched_start 进去
//     就不回来了），所以任务栈顶必须留在它下面，否则会互相踩。
#define TASK_STACK_SZ   0x0800u				// 每任务 2 KB
#define TASK1_STACK_TOP (STACK_TOP - TASK_STACK_SZ)	// 0x3800
#define TASK0_STACK_TOP (TASK1_STACK_TOP - TASK_STACK_SZ)// 0x3000
#define CTX_WORDS       16u				// 现场帧 = 16 字 = 64 字节
#define NTASK           2u

//=============================================================================
// 线程现场（**字段顺序就是 kernel.s 的帧偏移表**，改一边必须改另一边）
//=============================================================================
//   pc 放在 slot 0：那个槽本来对应 r0（硬连线 0、不用存），是被"偏移取 4*N"
//   顺手空出来的，放 PC 正好 —— 于是现场是完整的 64 字节，不多不少。
//   PC 走 MMIO（INTR_IRET_ADDR）而不是走寄存器组，所以**汇编完全不碰这个槽**。
struct ctx {
	unsigned pc;					// +0x00
	unsigned r1,  r2,  r3,  r4,  r5,  r6,  r7;	// +0x04 .. +0x1C
	unsigned r8,  r9,  r10, r11, r12, r13, r14, r15;// +0x20 .. +0x3C
};

static struct ctx *tcb[NTASK];		// 存**指针**，不是副本
static unsigned    cur;			// 当前线程号（0 / 1）
static volatile unsigned g_tick;	// 时间片计数，ISR 每次 ++

// ---- 汇编侧（threads/kernel.s）----
extern void    sched_entry(void);	// 中断向量
extern void    sched_start(struct ctx *fp);

// ---- 供汇编调用 ----
//   ⚠ **不要加 static**：只有非 static 函数 cproc 才会在 QBE IL 里发 `export`，
//     后端才会给它发 `.globl`，kernel.s 里那句 `jal ra, r0, @sched_switch`
//     才能跨 .mo 解析到它。加了 static 就变成链接期"未定义符号"。
//     （这就是本仓库刚修好的那个跨 .mo 链接问题。）
struct ctx *sched_switch(struct ctx *framep);

//=============================================================================
// LED：任务只改**自己那一格内存**，硬件只由调度器（ISR 里）写
//=============================================================================
//   为什么不让任务直接 `GPIO0_ODR ^= bit`：
//     两颗 LED 占的是**同一个寄存器**（ODR0 的 bit0/bit1），所以那是个
//     读-改-写，而定时器抢占可以落在 `lw` 和 `sw` **之间** —— 两个线程撞在
//     一起就丢更新。
//     仓库的 GPIO 只能整字节写，没有置位/清位寄存器，也没有原子指令，
//     所以"谁写硬件"这件事必须唯一。这里定成：**只有 ISR 写 ODR**。
//
//   于是：
//     * 任务侧：`g_led_on[k] ^= 1`。每个任务只碰**自己那一格**，两个任务
//       碰的不是同一个字，所以不存在竞争（自己的读改写只会被对方打断，
//       而对方改的是另一格）。
//     * ISR 侧：`led_publish()` 把两格合成一个字节写进 ODR。ISR 期间
//       `isr_running` 屏蔽嵌套，所以它是原子的。
//
//   ⚠ 顺带一个好处：**不再回读 ODR**。仓库里以前所有 GPIO 程序都只写 ODR、
//     只读 IDR，ODR 的回读路径从来没被用过（板上实测怀疑它读回 0，
//     见 README 的「已知问题」）。这条设计从根上不依赖它。
static volatile unsigned g_led_on[NTASK];	// 1 = 这颗灯要亮（低电平点亮）

// 每个任务**最近一次**翻转的时刻 / 距上一次翻转的间隔（单位：时间片 = 1ms）。
//   ⚠ 每个任务只写**自己那一格**，所以没有竞争。
static volatile unsigned g_prev_tick[NTASK];
static volatile unsigned g_period[NTASK];

//=============================================================================
// 串口：一条线只能一个人推
//=============================================================================
//   ⚠ 本板 UART 现在有 **2047 字节 TX FIFO**（uart_dev.v 的
//     `tx_ready = ~tx_fifo_full`）：`uart_putc` 只是"查 tx_ready → 写 DATA 入队"，
//     一个字节十几个时钟，"led[0] on\r\n" 这一行几 µs 就能全部入队，不用再等
//     87 µs/字节的线上时间。
//   ⚠ 但**一行是多次 uart_putc**：入队过程中仍可能被定时器换走（任务每 1 ms
//     换一次），两个线程各打各的就会在**行**级别互相插进来。这个窗口现在只有
//     微秒级，"几乎必然"变成"很难碰上"；开机时 task0/task1 前后差不到 1 ms
//     就开始打第一行，仍有概率踩到 —— 保留这个标志把概率压到 0，代价几乎为零。
//
//   ⚠ 这个标志不是临界区原语：`while(空); 置 1` 之间还有 2~3 拍的缝，
//     理论上两个线程能同时挤进去。要真的堵死只能关中断，而
//     `INTR_GLOBAL_EN = 0` 在这个设计里是**禁用**的（见 README §4）。
//     这里只是把"几乎必然"降到"几乎不可能"，够这个 demo 用。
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

// 灯翻转时的日志：`0 on` / `1 off`。
//   `g_led_on[k] == 1` 就是"亮"（硬件是低电平点亮，但 led_publish 里已经
//   把这个反过来了，这里说的是逻辑状态）。
//   ⚠ 换行用 `\r\n`：uart.h 里写了"`\n` 不会自动变 `\r\n`"，裸 `\n` 在终端上
//     是往下走但不回行首，几行之后就成了阶梯。要裸 `\n` 就改这一行。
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

//=============================================================================
// 调度器：由 kernel.s 在**保存完现场之后**调用
//   参数 framep = 刚存好的现场帧；返回 = 下一个线程的现场帧
//
//   这一段能安全地做读改写，是因为 isr_running 在整个 ISR 期间为 1
//   （硬件屏蔽嵌套中断），所以它不可打断。
//=============================================================================
struct ctx *sched_switch(struct ctx *framep)
{
	framep->pc = INTR_IRET_ADDR;	// ★ **必须最先读**：下面要写它，写完就没了

	// ⚠ 这两条的**顺序不能反**，仓库里已跑通的参考实现是
	//   test-instr/autotest/timer_cpu.asm:124,127 —— 先撤电平、再清挂起位。
	//
	//   先清 STATUS：定时器的 `irq = IE && EXPIRED` 是**电平**的
	//   （hsbus_timer.v:168）。清掉它，`irq_lines[0]` 就落下来。
	//   再清 irqs：此时 `irq_trig[0]` 已经不再被举起了，所以清掉就是真的清掉。
	//
	//   反过来写（先清 irqs、后清 STATUS）会怎样：清 irqs 的那一拍
	//   `irq_trig[0]` 还是 1，下一拍 `irqs <= irqs | irq_trig` 又把它置起来
	//   —— 而 irqs 是**粘滞**的。于是 iret 之后立刻再进一次 ISR，
	//   `cur` 翻两次又回到同一个线程，**两个任务永远不会真正交替**。
	TIMER0_STATUS = TIMER_STATUS_EXPIRED;	// ① 撤掉电平
	INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);	// ② 清挂起位（粘滞，只有写 1 才清）

	g_tick++;
	led_publish();			// 只有这里写 ODR —— 任务不碰硬件，见上面那节

	tcb[cur] = framep;		// 记下现场（一条 sw，不是 64 字节拷贝）
	cur ^= 1u;			// round-robin（只有两个线程）
	INTR_IRET_ADDR = tcb[cur]->pc;	// 下一个线程的返回地址
	return tcb[cur];
}

//=============================================================================
// 建线程：造一个假现场，让新线程和"被恢复的线程"走同一条恢复代码
//=============================================================================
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

//=============================================================================
// LED
//=============================================================================
//   LED0..LED3 镜像 ODR0[3:0]（pico_dbg_top.v: `assign led = gpio_odr[3:0]`），
//   **低电平点亮**。ODR0[7:4] 是 LCD_DEN + I2S 三根线，不能碰 —— 所以只能
//   异或自己那一位，不能整寄存器取反。
//
// 让出 CPU 直到过了 n 个时间片。
//   ⚠ 名字不叫 sleep：它**没有**把任务从就绪队列摘掉，是"忙等 + 被抢占"。
//     因为调度器是 round-robin，另一个线程照样拿到自己的时间片，所以两个
//     线程的进度是独立的 —— 对"两颗灯不同频率闪"这个目的完全够用。
//     要做真 sleep（阻塞 + 到点唤醒）需要任务状态 + 唤醒检查，见 README。
//=============================================================================
// 延时：**纯 CPU 空转计数**，完全不看 g_tick
//=============================================================================
//   设计取舍（用户定的）：定时器只负责"到点换人"（round-robin 时间片），
//   延时就是自己转圈。两个任务各转 N 圈后翻一次灯，而每个任务只在自己那一半
//   时间片里跑，所以两个灯的**周期之比 ≈ N0 : N1**（绝对快慢由 CPU 速度和
//   时间片一起决定，想整体变速就改 LOOP 数或改定时器 LOAD）。
//
//   好处：延时逻辑里没有任何跨任务的共享状态，中断往返碰不到它。
//   （之前用 g_tick 计数的版本在板上会提前返回，见 README 的「已知问题」。）
//
//   ⚠ 计数器必须是 **volatile**：否则空循环会被优化掉。
//
//   ⚠ 这里曾经踩过一个坑，记录一下，因为它解释了"为什么代码看着没问题、
//     灯却不对"：
//
//     以前这条循环是**跑不满**的 —— `busy_wait(500000)` 和 `busy_wait(50000)`
//     耗时几乎一样，于是"把 DELAY 调大没用、LED 周期不随参数变"。
//     查下来是 RTL 的 bug（不是这里）：被中断的那一拍如果正好是"已成立的
//     条件分支在改写 PC"，`iret_addr` 捕获到的是分支的 **fall-through**，
//     `iret` 于是返回到分支的下一条指令 —— 循环提前几十~几万圈就出来。
//     定位与修法见 threads/README.md 与 rtl-design/cpu_2bus_ver.v 的 pc_next。
//
//     **那份 RTL 已经修好（板上验证过）**，所以下面直接写最朴素的 C 循环即可。
//     万一要跑的是**旧的比特流**，把 `busy_wait(n)` 换成 kernel.s 里的
//     `delay_loops(n)` 就行（同一条循环，回边用无条件 `jal`，中断抢不走）。
static void busy_wait(unsigned n)
{
	volatile unsigned k = n;

	while (k--) {
	}
}

//=============================================================================
// 两个线程
//=============================================================================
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

//=============================================================================
// 启动
//=============================================================================
// ⚠ 配置**全都在这里做完**，包括把定时器直接跑起来。全局中断使能**谁都不用写**：
//   它由 `iret` 自己恢复（intr_ctrl 的 0x3E4，复位值就是"开"），与"跳回线程 PC"
//   同一个沿。所以本文件里没有 `INTR_GLOBAL_EN = 1`，线程体也是干净的循环。
//
//   为什么"自己写 INTR_GLOBAL_EN = 1 开中断"在哪儿写都不行
//   --------------------------------------------------------
//     中断被受理那一拍，intr_ctrl 把 **cpu_pc**（即将执行、还没执行的那条）
//     记进 iret_addr，sched_switch 再把它当成"这个线程的返回地址"存进 TCB。
//     而 `iret` 跳的是 iret_addr 这个**寄存器**，不是帧里的 pc 槽 —— 线程
//     "返回到哪儿"完全由被捕获得那一拍决定。
//
//     所以只要开中断的指令还在跳板（sched_start / restore_tail）里，第一次
//     受理就可能把**跳板里的 PC** 记成线程的返回地址：线程下次被切回来，
//     restore_tail 先跑一遍，然后 iret 到那个跳板 PC —— 跳板被执行第二遍，
//     最坏记到的正是 `iret` 自己，PC 永久停在那儿，这个线程一动不动。
//     仿真里是确定性复现（时间片 4000 拍，走到开中断时定时器早就过期），
//     真板子上只是窗口错开了而已。探针实测见 threads/README.md §4。
//
//     交给 iret 就没有这个问题：那条指令**就是**进线程本身，它之前不存在
//     "已经开了中断、人还在跳板里"的拍子。
int main(void)
{
	// ---- 用户串口：DIV 必须写（复位值 116 是给 13.5MHz 的，本板 27MHz）----
	uart_init();

	// ---- 中断控制器 ----
	INTR_IRQS                = IRQ_ALL_BITS;	// 清上电残留
	INTR_ISR_VEC(IRQ_TIMER0) = (unsigned)sched_entry;	// irq0 的入口
	INTR_TRIG_TYPE           = 0u;	// 电平触发（intr_ctrl.v:179-181；
					// 与已跑通的 timer_cpu.asm:49 一致）
	INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);	// 放行定时器通道 0

	// ---- 定时器：直接让它跑起来（IRQ 还没开，所以安全）----
	TIMER0_COUNT = 0u;		// EN 0->1 且 COUNT==0 时自动装载 LOAD
	TIMER0_LOAD  = TICK_CYCLES;
	TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE;

	// ---- 线程 ----
	create_task(0u, task0, TASK0_STACK_TOP);
	create_task(1u, task1, TASK1_STACK_TOP);
	GPIO0_ODR = GPIO0_LED_ALL_OFF;	// 四颗灯先熄（低电平点亮 -> 写 1 是灭）

	cur            = 0u;
	INTR_IRET_ADDR = tcb[0]->pc;	// sched_start 不写它，这里写
	sched_start(tcb[0]);		// ★ 永不返回：restore 完 iret 进 task0

	return 0;			// 到不了
}
