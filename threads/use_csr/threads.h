#ifndef USE_CSR_THREADS_H
#define USE_CSR_THREADS_H

#include "../../stdlib/stdint.h"

//=============================================================================
// 两条线程的配置 —— 组号 == tid，**组 0 是内核**，所以线程从 1 开始
//=============================================================================

#define th0_tid 1
#define th1_tid 2

// 栈布局（都在低 32K，`li`/`lw` 的 16 位立即数可达；内存图见 crt0.s）
//   0x4000 ─┬─ 内核栈顶 = 组 0 的 sp（crt0 的 `lui sp, 0x4`），向下长
//   0x3800 ─┴─ th0 栈顶（组 1），向下长
//   0x3000 ─── th1 栈顶（组 2），向下长
//   0x2800 ─── 每条线程 2KB；再往下就是代码/数据（段布局远在其下）
//   ⚠ 栈顶必须 < 0x8000：`li sp, imm16` 是 16 位**有符号**的，≥ 0x8000 会变成
//     负数、sp 指到 0xFFFF_xxxx（MMIO 区）。这里由 tm_create_task 存进 tcbs，
//     再由 tm_th_init 用 lw 装进 sp（不是 li，不受位宽限制，但仍按这个约定写）。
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
