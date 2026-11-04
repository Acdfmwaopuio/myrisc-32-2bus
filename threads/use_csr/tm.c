#include "tm.h"

ctx      tcbs[task_cnt + 1];
uint32_t cur_tid = 0;

void tm_init(void)
{
     INTR_IRQS                = IRQ_ALL_BITS;		// 清上电残留
     INTR_ISR_VEC(IRQ_TIMER0) = (uint32_t)tm_sch_entry;	// irq0 的入口
     INTR_TRIG_TYPE           = 0u;			// 电平触发
     INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);	// 放行定时器通道 0
     TIMER0_COUNT = 0u;		// EN 0->1 且 COUNT==0 时自动装载 LOAD
     TIMER0_LOAD  = TICK_CYCLES;
     TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE;

     // ⚠ 这里不需要"先关中断再配置"：isr_global_en 的**复位值是 0**
     //   （intr_ctrl.v 的复位块），中断要等到第一次 `iret` 才真的放行 ——
     //   也就是 tm_sch_exit 末尾那一下。所以初始化期间定时器到期不会插进来。
}

// 简单的完全平等时间片轮转。⚠ 组 0 是内核，不参与轮转。
static inline void set_next_tid(void)
{
     if(cur_tid < task_cnt) cur_tid++;
     else                   cur_tid = 1;
}

// 传入/传出的东西全在**内存**里（cur_tid / tcbs），不碰任何寄存器 ——
// 这正是它可以在内核组里裸跑 C 的原因。
uint32_t tm_sch_sw(void)
{
     tcbs[cur_tid].pc = INTR_IRET_ADDR;		// 存被打断线程的 pc（**只有这一个**）
     TIMER0_STATUS = TIMER_STATUS_EXPIRED;	// 撤掉电平
     INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);	// 清挂起位

     set_next_tid();

     INTR_IRET_ADDR = tcbs[cur_tid].pc;
     return cur_tid;				// 组号 == tid，汇编拿它去 swctx
}

void tm_create_task(uint32_t tid, void (*entry)(void), uint32_t sp)
{
     // ⚠ 首次 dispatch 的 pc 一律填**统一入口** tm_th_init，不是 entry 本身：
     //   新组寄存器全 0，sp=0，直接进 C 函数会拿 sp=0 开栈（0xFFFF_xxxx = MMIO）。
     //   tm_th_init 在自己组里靠 rdctx 认出组号，从本表取 sp/entry 再跳。
     // ⚠ entry 必须单独一字段、**不能借用 pc**：pc 会被 ISR 随时改写，
     //   而 tm_th_init 中途被抢占后还要靠 entry 继续（见 tm_arch.asm）。
     tcbs[tid].pc      = (uint32_t)tm_th_init; //每个线程第一次运行会先进入线程初始化代码，初始化sp并跳入线程体
     tcbs[tid].sp_init = (uint32_t)sp;
     tcbs[tid].entry   = (uint32_t)entry;
}

uint32_t tm_th_init_c(uint32_t tid)
{
  uint32_t thread_entry;
  thread_entry = tcbs[tid].entry;
  //别的初始化内容：
  
  //初始化结束
  return thread_entry;
}
