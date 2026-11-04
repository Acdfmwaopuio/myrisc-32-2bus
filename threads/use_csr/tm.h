#ifndef USE_CSR_TM_H
#define USE_CSR_TM_H

#include "../../stdlib/stdint.h"
#include "../../devices/intr_ctrl.h"
#include "../../devices/timers/timers.h"

//=============================================================================
// use_csr —— 用**寄存器组**做上下文切换的线程管理器
//
// 和 ../handwr/ 那份对照着看最清楚，两者只差"现场存在哪儿"：
//
//   handwr/   ctx = { pc, regs[15] }
//             切换时在汇编里整组存/取（15 条 sw + 14 条 lw + 2 条 addi），
//             还要把 sp 当参数/返回值递给 C（mv a0, sp ... mv sp, a0）。
//
//   use_csr/  ctx = { pc, sp_init, entry }
//             15 个通用寄存器本来就住在**各自的寄存器组**里 —— 切组就是改
//             BSRAM 地址的高位（见 rtl-design/regf.v 的「上下文维度」），
//             一条 `swctx` 的事，一个寄存器都不用存。sp_init/entry 不是"现场"，
//             只在**首次启动**用一次：新组寄存器全 0，线程连 sp 都没有，所以
//             所有线程共用一个入口 tm_th_init（靠 rdctx 认组号，再回来取这两项）。
//
// ⚠ 组号 == tid == tcbs 下标，**组 0 是内核**（不是线程）。
//   内核固定在 0 不是随手挑的：swctx 展开成 `csrrw r0, X, r0, 0`，X 里的值取自
//   **当前组**；只有 X = r0 时才一个 scratch 都不用（r0 硬连线 0）。见 tm_arch.asm。
//
// ⚠ PC 仍然要存：iret_addr 是**一个**硬件寄存器，没有组维度。所以 tcb 里那个
//   uint32_t 省不掉 —— 省掉的是另外 15 个。
// ⚠ entry 也**不能**借用 pc 存：pc 每次抢占都会被 ISR 改写，而 tm_th_init 中途
//   被打断后还要靠 entry 继续。所以 entry 单独一字段，调度器从不碰它。
//=============================================================================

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
uint32_t tm_th_init_c(uint32_t tid);

// 在**内核组**里跑：存 pc、清定时器、轮转，返回下一个线程的组号（放在 a0 里回去）
uint32_t tm_sch_sw(void);

// tm_arch.asm
void tm_th_init(void);
void tm_sch_entry(void);		// 定时器 ISR 入口（向量表里登记的就是它）
void tm_sch_exit(uint32_t tid);		// 切到组 tid 并 iret 进去，**永不返回**。
					//   ISR 尾部和"首次进入调度"共用这一段
// 时间片。和 ../handwr/ 一样取 20ms @ 27MHz。
//   ⚠ 别为了"切换看起来更频繁"把它压小：一次切换里有一次 C 调用、4 次 MMIO
//     （读/写 INTR_IRET_ADDR、清 TIMER0_STATUS/INTR_IRQS），实测约 380 拍。
//     时间片一旦逼近这个数，CPU 就基本住在 ISR 里了 —— 仿真里压到 300 拍时
//     两条线程 400 万拍只各跑了 2 轮，就是这个现象。
//     （切组本身是零代价的，贵的是那几次 MMIO；真要缩短时间片，先省 MMIO。）
#ifndef TICK_CYCLES
#define TICK_CYCLES  540000u		// 20ms @ 27MHz
#endif

#endif
