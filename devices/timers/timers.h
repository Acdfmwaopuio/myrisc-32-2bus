#ifndef MYRISC32_TIMERS_H
#define MYRISC32_TIMERS_H

#include "../mem_map.h"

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


#define TIMER_LOAD_1MS  27000u

#endif // MYRISC32_TIMERS_H
