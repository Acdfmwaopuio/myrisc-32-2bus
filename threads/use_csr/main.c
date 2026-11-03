#include "tm.h"
#include "threads.h"
#include "uart.h"

#define first_tid th0_tid	// 调度系统启动后第一个执行的 tid

void main(void)
{
     uart_init();
     tm_init();

     // 登记两条线程：线程体 + 各自的栈顶。首次 dispatch 统一走 tm_th_init
     // （它在**自己的组**里把 sp 装好再跳进线程体），不再需要每条线程一份入口桩。
     tm_create_task(th0_tid, th0, th0_stk_top);
     tm_create_task(th1_tid, th1, th1_stk_top);

     // 把第一个执行的线程设为 th0
     cur_tid        = first_tid;
     INTR_IRET_ADDR = tcbs[first_tid].pc;	// = tm_th_init

     // 通过iret立即切换到第一个线程
     tm_sch_exit(first_tid);

     // 不应该执行到这里
     while(1);
}
