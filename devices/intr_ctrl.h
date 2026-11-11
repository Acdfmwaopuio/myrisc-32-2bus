//=============================================================================
// devices/intr_ctrl.h —— 中断控制器寄存器表 + 中断号
//
// 地址出处：设备基址见 devices/mem_map.h（INTR_BASE），寄存器分区抄自
//           RTL rtl-design/intr_ctrl.v 文件头「地址分区」。
// 中断号出处：接线唯一来源 rtl-design/irq_map.v「位号 = 中断号 = 优先级」。
//=============================================================================
#ifndef MYRISC32_INTR_CTRL_H
#define MYRISC32_INTR_CTRL_H

#include "mem_map.h"

//=============================================================================
// 寄存器（@ 0xFFFF_F000）—— 1KB 窗口
//=============================================================================
//   0x000 - 0x01F   控制/状态寄存器（8 槽）
//   0x020 - 0x3DF   ISR 向量表 4*N_IRQ（N_IRQ = 16 -> 0x20..0x5F）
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
//
// ⚠ 写 INTR_SW_TRIG 是**直接置挂起位**：它绕过 isr_en/global_en，`intr` 立刻变高，
//   CPU 在当前指令边界就会进中断。所以**先配好该号的向量表项**再写它，否则
//   isr_entry 读回 0、CPU 一跳就到 PC=0（2026-11 板上实测踩过：isr_running 卡在 1，
//   之后所有中断都不再进）。软件触发更适合当"中断路径自检"，不是普通的事件源。

// ⚠ INTR_IRQS 是**粘滞**的，只有写 1 才清（intr_ctrl.v:193）。ISR 里不清它，
//   `iret` 之后会立刻重入同一个中断 —— 任务一行都跑不到。

//=============================================================================
// 中断号（位号 = irq_lines 位 = intr_ctrl 的中断号）
//   接线唯一来源：rtl-design/irq_map.v（改号只改那一个文件，然后同步这里）
//=============================================================================
//   固定优先级：**号小者优先**（8051 风格）。2026-11 起 16 位、**一位一个源**，
//   不再有 "timer 与 exti 或在一起" / "UART 借 exti[4]" 那种线与。
//   号 15 保留：intr_ctrl 无挂起时 0x10 读回 15（IRQ_NONE），别分配出去。
//   （16 而不是 32：32 个向量表项的两个 32:1 读 mux 会把 20K 的 LUT4 顶到
//    96%，实测见 rtl-design/irq_map.v 文件头。）
//
//   UART 收/发**各占一个号**：RX 排在 TX 前 —— RECEIVE 水位到了不排空会丢字节
//   （uart_dev 满时静默丢），TX 水位到了不补只是线上有气泡。
//   两者都是**电平水位**：默认水位 = 收满 / 排空（8051 的 RI / TI 语义）。
//   想用"一次发送完成事件"的语义，把 isr_trig_type 的 bit5 配成 1（上跳沿）。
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
