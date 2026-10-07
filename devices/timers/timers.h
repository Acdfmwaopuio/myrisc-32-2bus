//=============================================================================
// devices/timers/timers.h —— 定时器/计数器寄存器表
//
// 地址出处：设备基址见 devices/mem_map.h（TIMER_BASE），寄存器映射与 CTRL 位
//           抄自 RTL devices/timers/hsbus_timer.v 文件头「寄存器映射」。
//=============================================================================
#ifndef MYRISC32_TIMERS_H
#define MYRISC32_TIMERS_H

#include "../mem_map.h"

//=============================================================================
// 寄存器（@ 0xFFFF_EC00）—— 两个通道共用一个总线口
//=============================================================================
//   通道 0：+0x00..+0x0C     通道 1：+0x10..+0x1C     +0x20 以上是空槽
#define TIMER0_CTRL   (*(volatile unsigned *)(TIMER_BASE + 0x00))
#define TIMER0_LOAD   (*(volatile unsigned *)(TIMER_BASE + 0x04))	// 重载值；EN 0->1 且 COUNT==0 时自动装载
#define TIMER0_COUNT  (*(volatile unsigned *)(TIMER_BASE + 0x08))	// 当前值，可读可写
#define TIMER0_STATUS (*(volatile unsigned *)(TIMER_BASE + 0x0C))	// 到期标志，**写 1 清除**（W1C）
#define TIMER1_CTRL   (*(volatile unsigned *)(TIMER_BASE + 0x10))
#define TIMER1_LOAD   (*(volatile unsigned *)(TIMER_BASE + 0x14))
#define TIMER1_COUNT  (*(volatile unsigned *)(TIMER_BASE + 0x18))
#define TIMER1_STATUS (*(volatile unsigned *)(TIMER_BASE + 0x1C))

// CTRL 位
#define TIMER_EN         (1u << 0)	// 1 = 计数中
#define TIMER_PERIODIC   (1u << 1)	// 0 = 单次，1 = 周期
#define TIMER_IE         (1u << 2)	// 1 = 允许中断输出到 irq
#define TIMER_SRC_EXT    (1u << 3)	// 0 = 内部时钟（每 clk 减 1），1 = 外部 cnt_in 边沿
#define TIMER_EDGE_FALL  (1u << 4)	// 仅计数器模式：引脚边沿极性
#define TIMER_STATUS_EXPIRED (1u << 0)	// STATUS 的到期位（W1C）

// ⚠ 定时器的 `irq = IE && EXPIRED`（hsbus_timer.v:168）是**电平且粘滞**的。
//   ISR 里必须写 `TIMER0_STATUS = TIMER_STATUS_EXPIRED;` 把电平撤掉 ——
//   只清 intr_ctrl 的挂起位是不够的，下一拍电平还在、会被重新置起来。
//   两处都清才是完整的一步（参考实现：test-instr/autotest/timer_cpu.asm:124,127）。

// 27MHz 时钟下 1 毫秒的 LOAD 值（= 27e6 / 1000）。
//   ⚠ **别**写成带乘法的宏（`MS_TO_LOAD(ms)` 之类）：默认构建里乘除单元可能
//     被裁掉（rtl-design/alu.v:62 的 USE_MULDIV），`ms * 27000` 会编出 `mulu`，
//     仿真里那条指令的语义取决于有没有 -D USE_MULDIV。宁可手算成常量。
#define TIMER_LOAD_1MS  27000u

#endif // MYRISC32_TIMERS_H
