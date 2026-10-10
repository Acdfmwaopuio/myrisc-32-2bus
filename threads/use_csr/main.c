#include "tm.h"
#include "threads.h"
#include "uart.h"

#define first_tid th0_tid	// 调度系统启动后第一个执行的 tid

void main(void)
{
     uart_init();
     tm_init();

     // 登记两条线程。⚠ 传的是**入口桩**，不是 th0/th1 本身 —— 见 threads_arch.asm。
     tm_create_task(th0_tid, th0_start);
     tm_create_task(th1_tid, th1_start);

     // 把第一个执行的线程设为 th0
     cur_tid        = first_tid;
     INTR_IRET_ADDR = tcbs[first_tid].pc;

     // 开始调度。**不返回**；末尾那条 iret 也是中断真正放行的地方。
     tm_sch_start(first_tid);

     // 不应该执行到这里
     while(1);
}
