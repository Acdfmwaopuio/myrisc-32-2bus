#ifndef HANDWR_THREADS_H
#define HANDWR_THREADS_H

#include "stdint.h"

#define glo_stk_top 0x4000
#define task_stk_sz 0x800

#define th0_delay (1<<18)
#define th1_delay (1<<17)

#define th0_tid 0
#define th1_tid 1

#define th0_stk_top (glo_stk_top - task_stk_sz)
#define th1_stk_top (th0_stk_top - task_stk_sz)

void th0(void);
void th1(void);

#endif
