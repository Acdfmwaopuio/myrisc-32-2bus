#ifndef HANDWR_TM_H
#define HANDWR_TM_H

#include "../../stdlib/stdint.h"
#include "../../devices/intr_ctrl.h"
#include "../../devices/timers/timers.h"	
//上下文
typedef struct {
     uint32_t pc;
     uint32_t regs[15];
} ctx;

#define ctx_words (sizeof(ctx) / sizeof(uint32_t))

#define task_cnt 2
extern ctx* tcbs [task_cnt]; //容量为线程数量的指向tcb指针的数组
extern uint32_t cur_tid;

void tm_init(void);
void tm_create_task(uint32_t tid, void (*entry)(void), uint32_t stack_top);

//tm_arch.asm
void tm_sch_start(ctx *first);
void tm_sch_entry(void);

#ifndef TICK_CYCLES
#define TICK_CYCLES  540000u		//一个时间片 = 20ms @ 27MHz
#endif

#endif
