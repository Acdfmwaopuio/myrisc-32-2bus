#ifndef USE_CSR_TM_H
#define USE_CSR_TM_H

#include "../../stdlib/stdint.h"
#include "../../devices/intr_ctrl.h"
#include "../../devices/timers/timers.h"


typedef struct {
     uint32_t pc;		// 下次恢复时跳到哪儿（首次 = 统一入口 tm_th_init）
     uint32_t sp_init;		// 首次进入 tm_th_init 时装进 sp
     uint32_t entry;		// 线程体地址；tm_th_init 摆好 sp 后跳过去
     uint32_t _pad;		// 仅为了让 sizeof(ctx)==16：tm_arch.asm 用 tid<<4 取下标
} ctx;

#define task_cnt 2

// 组号从 1 开始（组 0 归内核），所以表长 +1，下标 0 不用。
extern ctx      tcbs[task_cnt + 1];
extern uint32_t cur_tid;

void tm_init(void);
void tm_create_task(uint32_t tid, void (*entry)(void), uint32_t sp);
uint32_t tm_th_init_c(ctx *tp);

// 在**内核组**里跑：存 pc、清定时器、轮转，返回下一个线程的组号（放在 a0 里回去）
uint32_t tm_sch_sw(void);

// tm_arch.asm
void tm_th_init(void);
void tm_sch_entry(void);		// 定时器 ISR 入口（向量表里登记的就是它）
void tm_sch_exit(uint32_t tid);		// 切到组 tid 并 iret 进去，**永不返回**。
#ifndef TICK_CYCLES
#define TICK_CYCLES  540000u		// 20ms @ 27MHz
#endif

#endif
