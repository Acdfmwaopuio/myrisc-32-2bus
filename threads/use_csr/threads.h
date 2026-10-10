#ifndef USE_CSR_THREADS_H
#define USE_CSR_THREADS_H

#include "../../stdlib/stdint.h"

//=============================================================================
// 两条线程的配置 —— 组号 == tid，**组 0 是内核**，所以线程从 1 开始
//=============================================================================

#define th0_tid 1
#define th1_tid 2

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

// threads_arch.asm —— 每条线程的**入口桩**（首次被派出去时跑的那两条）。
//   ⚠ 登记进 tcb 的必须是这两个，不是 th0/th1 本身：新组的 512 行全是 0，
//     所以 sp = 0，直接进 C 函数会拿 sp=0 开栈（算出来是 0xFFFF_xxxx = MMIO）。
void th0_start(void);
void th1_start(void);

#endif
