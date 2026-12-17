#ifndef USE_CSR_THREADS_H
#define USE_CSR_THREADS_H

#include "../../stdlib/stdint.h"

/* 两条线程的配置 —— 组号 == tid，**组 0 是内核**，所以线程从 1 开始 */

#define th0_tid 1
#define th1_tid 2

#define glo_stk_top 0x4000
#define task_stk_sz 0x800
#define th0_stk_top (glo_stk_top - task_stk_sz)
#define th1_stk_top (th0_stk_top - task_stk_sz)

// 各自忙等多久再打下一个字母（只为让输出看得清，随便调）。
//   用 #ifndef 兜着，好让仿真用 -D 压小（见 test-instr/autotest/run_use_csr.sh）。
#ifndef TH0_LOOPS
#define TH0_LOOPS (1u << 18)
#endif
#ifndef TH1_LOOPS
#define TH1_LOOPS (1u << 17)
#endif

void th0(void);
void th1(void);

#endif
