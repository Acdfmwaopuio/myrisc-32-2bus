#include "tm.h"
#include "threads.h"
#include "uart.h"

void main(void)
{
     uart_init();
     tm_init();

     tm_create_task(th0_tid, &th0, th0_stk_top);
     tm_create_task(th1_tid, &th1, th1_stk_top);
     
     cur_tid        = 0;
     INTR_IRET_ADDR = tcbs[0]->pc;	
     tm_sch_start(tcbs[0]);

     while(1);
}
