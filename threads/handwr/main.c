#include "tm.h"
#include "threads.h"
#include "uart.h"

#define first_tid th0_tid //调度系统启动后第一个执行的tid

void main(void)
{
     uart_init();
     tm_init();
     //创建线程
     tm_create_task(th0_tid, &th0, th0_stk_top);
     tm_create_task(th1_tid, &th1, th1_stk_top);
     //把第一个执行的线程设为线程0
     cur_tid        = first_tid;
     INTR_IRET_ADDR = tcbs[first_tid]->pc;
     //开始调度
     tm_sch_start(tcbs[first_tid]);
     //不应该执行到这里
     while(1);
}
