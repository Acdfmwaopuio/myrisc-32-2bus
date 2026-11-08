//=============================================================================
// devices/intr_ctrl.h —— 中断控制器寄存器表 + 中断号
//
// 地址出处：设备基址见 devices/mem_map.h（INTR_BASE），寄存器分区抄自
//           RTL rtl-design/intr_ctrl.v 文件头「地址分区」。
// 中断号出处：接线在 rtl-design/soc_v2.v 文件末「位号 = 中断号」。
//=============================================================================
#ifndef MYRISC32_INTR_CTRL_H
#define MYRISC32_INTR_CTRL_H

#include "mem_map.h"

//=============================================================================
// 寄存器（@ 0xFFFF_F000）—— 1KB 窗口
//=============================================================================
//   0x000 - 0x01F   控制/状态寄存器（8 槽）
//   0x020 - 0x3DF   ISR 向量表 4*N_IRQ（N_IRQ = 8 -> 0x20..0x3F）
//   0x3E0 - 0x3FF   附属寄存器区（贴窗口顶部，加新寄存器不会挤到向量表）
#define INTR_GLOBAL_EN  (*(volatile unsigned *)(INTR_BASE + 0x00))	// 全局中断使能（写 1 开）
#define INTR_ISR_EN     (*(volatile unsigned *)(INTR_BASE + 0x04))	// 每个中断源的使能位
#define INTR_TRIG_TYPE  (*(volatile unsigned *)(INTR_BASE + 0x08))	// 0 = 电平触发，1 = 边沿触发
#define INTR_IRQS       (*(volatile unsigned *)(INTR_BASE + 0x0C))	// **写 1 清除**（W1C），读 = 挂起位
#define INTR_SW_TRIG    (*(volatile unsigned *)(INTR_BASE + 0x10))	// 写：软件触发中断（写 1 置位）
#define INTR_ID         (*(volatile unsigned *)(INTR_BASE + 0x10))	// 读：当前中断号（只读，同地址）
#define INTR_ISR_ENTRY  (*(volatile unsigned *)(INTR_BASE + 0x14))	// 读：当前中断入口（只读）
#define INTR_IRET_ADDR  (*(volatile unsigned *)(INTR_BASE + 0x3E0))	// iret 返回地址，**可读可写**
// 下一次 iret 之后的中断使能（**只影响 iret**，写它的时候不会立刻开中断）——
// "开中断"和"进线程"因此是同一条 iret 做的事，中间没有能被打断的窗口。
// 复位值是 1（iret = "返回之后中断是开的"），所以线程程序**不需要写它**；
// 要派一个"关着中断跑"的线程才写 0。
#define INTR_IRET_GLB_EN (*(volatile unsigned *)(INTR_BASE + 0x3E4))
#define INTR_ISR_VEC(n) (*(volatile unsigned *)(INTR_BASE + 0x20 + 4 * (n)))	// isr_addr[n]

// ⚠ INTR_SW_TRIG / INTR_ID 是**同一个地址**的写/读两面（intr_ctrl.v 的 0x10 槽），
//   用两个名字是为了让代码自解释；别以为有两个寄存器。

// ⚠ INTR_IRQS 是**粘滞**的，只有写 1 才清（intr_ctrl.v:193）。ISR 里不清它，
//   `iret` 之后会立刻重入同一个中断 —— 任务一行都跑不到。

//=============================================================================
// 中断号（位号 = intr_ctrl 的 irq_lines 位，接线见 soc_v2.v 文件末）
//=============================================================================
//   ⚠ 0 / 1 / 4 是**共用**的（线与，不是独占）：
//     0/1 = 外部 exti[0]/exti[1] | 片上定时器通道 0/1
//     4   = 外部 exti[4] | UART 的"发送排空"事件（tx_empty 的上升沿脉冲）
//   共用中断号不再能区分来源：ISR 要读外设自己的状态（定时器 STATUS / UART STAT）。
#define IRQ_TIMER0      0	// exti[0] | timer_irq0
#define IRQ_TIMER1      1	// exti[1] | timer_irq1
#define IRQ_EXTI2       2
#define IRQ_EXTI3       3
#define IRQ_EXTI4       4	// ⚠ 与 IRQ_UART1_TX_DONE 同一根线（线与）
#define IRQ_UART1_TX_DONE 4	// exti[4] | UART tx_empty 上升沿 = "发送完成"
#define IRQ_UART1_RX    5	// rx_req（有数据可读）
#define IRQ_UART1_TX    6	// tx_ready（TX FIFO 未满）—— 电平几乎恒 1，
				// **别**当"发送完成"用，那个看 IRQ_UART1_TX_DONE
#define IRQ_DMA         7

#define IRQ_BIT(n)  (1u << (n))
#define IRQ_ALL_BITS 0xFFu		// 8 个中断源的全 1 掩码（N_IRQ = 8）

#endif // MYRISC32_INTR_CTRL_H
