#ifndef MYRISC32_INTR_CTRL_H
#define MYRISC32_INTR_CTRL_H

#include "mem_map.h"

#define INTR_GLOBAL_EN  (*(volatile unsigned *)(INTR_BASE + 0x00))	// 全局中断使能（写 1 开）
#define INTR_ISR_EN     (*(volatile unsigned *)(INTR_BASE + 0x04))	// 每个中断源的使能位
#define INTR_TRIG_TYPE  (*(volatile unsigned *)(INTR_BASE + 0x08))	// 0 = 电平触发，1 = 边沿触发
#define INTR_IRQS       (*(volatile unsigned *)(INTR_BASE + 0x0C))	// **写 1 清除**（W1C），读 = 挂起位
#define INTR_SW_TRIG    (*(volatile unsigned *)(INTR_BASE + 0x10))	// 写：软件触发中断（写 1 置位）
#define INTR_ID         (*(volatile unsigned *)(INTR_BASE + 0x10))	// 读：当前中断号（只读，同地址）
#define INTR_ISR_ENTRY  (*(volatile unsigned *)(INTR_BASE + 0x14))	// 读：当前中断入口（只读）
#define INTR_IRET_ADDR  (*(volatile unsigned *)(INTR_BASE + 0x3E0))	// iret 返回地址，**可读可写**
#define INTR_IRET_GLB_EN (*(volatile unsigned *)(INTR_BASE + 0x3E4))
#define INTR_ISR_VEC(n) (*(volatile unsigned *)(INTR_BASE + 0x20 + 4 * (n)))	// isr_addr[n]


// ⚠ INTR_IRQS 是**粘滞**的，只有写 1 才清（intr_ctrl.v:193）。ISR 里不清它，
//   `iret` 之后会立刻重入同一个中断 —— 任务一行都跑不到。

#define IRQ_T0          0	// 定时器/计数器通道 0 溢出（**最高优先级**，调度 tick）
#define IRQ_T1          1	// 定时器/计数器通道 1 溢出（模式互斥，一个号够）
#define IRQ_INT0        2	// exti[0]
#define IRQ_INT1        3	// exti[1]
#define IRQ_UART1_RX    4	// RX 缓冲区水位（默认：收满）
#define IRQ_UART1_TX    5	// TX 缓冲区水位（默认：排空 = 发送完成）
#define IRQ_DMA         6	// DMA 完成（err 由 ISR 读 DMA STAT 分辨，不占号）
#define IRQ_EXTI2       7	// exti[2]
#define IRQ_EXTI3       8	// exti[3]
#define IRQ_EXTI4       9	// exti[4]
#define IRQ_NONE       15	// 读 0x10 的返回值：当前无挂起

// 兼容别名：2026-11 之前这两个叫 IRQ_TIMER0 / IRQ_TIMER1（号没变，还是最高的两个），
// 线程库（threads/*.c）等老代码还在用旧名字。
#define IRQ_TIMER0      IRQ_T0
#define IRQ_TIMER1      IRQ_T1

#define IRQ_BIT(n)  (1u << (n))
#define IRQ_ALL_BITS 0xFFFFu	// 16 个中断源的全 1 掩码（N_IRQ = 16）

#endif // MYRISC32_INTR_CTRL_H
