//=============================================================================
// irq_map.v -- 中断源 -> 16 位中断线的**唯一一份接线表**（纯连线，零逻辑）
//
//   为什么单独成模块：以前这张表散在 soc_v2.v 末尾的 `assign nb_irq_lines=...`
//   里，而且用 `|` 把定时器/UART 并到 exti 的线上（8 位不够用）。位号同时是
//   **中断号**和**优先级**（号小者高），软件侧 devices/intr_ctrl.h、文档和这里
//   必须三处一致 —— 单独立一个模块，改号只改这一个文件，也便于单测直接核对。
//
//   ⚠ 本文件只做连线：**任何地方都不许写 `|`**（一位一个源是这次改造的目的）。
//
//   位号 = 中断号 = 固定优先级（号小者高，8051 风格）：
//     0  T0            定时器/计数器通道 0 溢出（电平粘滞，IE && EXPIRED）
//     1  T1            通道 1 溢出
//     2  INT0          exti[0]（外部中断线，板级/MCU 注入）
//     3  INT1          exti[1]
//     4  UART1_RX      RX 缓冲区水位（复位值 = 收满 => 8051 RI 风格）
//     5  UART1_TX      TX 缓冲区水位（复位值 = 排空 => 8051 TI 风格）
//     6  DMA          搬运完成（err 由 ISR 读 DMA STAT 分辨，不占号）
//     7  EXTI2         exti[2]
//     8  EXTI3         exti[3]
//     9  EXTI4         exti[4]
//    10..14          预留（SDRAM 完成 / SD / I2C / SPI / GPIO 边沿…）
//    15               **保留**：intr_ctrl 无挂起时 0x10 读回 15（IRQ_NONE），
//                     所以不能分配给任何源
//
//   优先级说明：0（T0）最高 —— 调度 tick 用它；4 在 5 之前是**故意的**：
//   RX 水位到了不排空会丢字节（uart_dev 满时静默丢），TX 水位到了不补只是
//   线上有气泡，所以接收优先。
//
//   为什么是 16 位而不是 32 位（2026-11 实测）
//   ------------------------------------------
//   32 源那版把 LUT4 顶到 19926/20736 = 96%（20K 上不能布局）。涨的大头不是
//   DFF，而是 `isr_addr` 的**两个 32:1 读 mux**（isr_entry 一个、软件读 0x14
//   一个）。16 源把 mux 从 32:1 降到 16:1，成本约降到 1/3~1/4，而现有全部源
//   （10 个）一个不少。真要上 32 源，唯一划算的做法是把向量表搬进 1 块
//   BSRAM（见 intr_ctrl.v 文件头），不是加宽这里。
//=============================================================================
module irq_map
  (
   input  [4:0]	exti,		// 外部中断输入（5 根）
   input	timer0_irq,		// 定时器通道 0 溢出（电平）
   input	timer1_irq,		// 定时器通道 1 溢出（电平）
   input	uart1_rx_wmk,		// UART RX 缓冲区水位命中（电平）
   input	uart1_tx_wmk,		// UART TX 缓冲区水位命中（电平）
   input	dma_irq,		// DMA 完成
   output [15:0] irq_lines
   );

   assign irq_lines[ 0] = timer0_irq;		// T0  最高优先级
   assign irq_lines[ 1] = timer1_irq;		// T1
   assign irq_lines[ 2] = exti[0];		// INT0
   assign irq_lines[ 3] = exti[1];		// INT1
   assign irq_lines[ 4] = uart1_rx_wmk;		// UART RX 水位（接收优先）
   assign irq_lines[ 5] = uart1_tx_wmk;		// UART TX 水位
   assign irq_lines[ 6] = dma_irq;		// DMA 完成
   assign irq_lines[ 7] = exti[2];		// EXTI2
   assign irq_lines[ 8] = exti[3];		// EXTI3
   assign irq_lines[ 9] = exti[4];		// EXTI4

   assign irq_lines[14:10] = 5'h00;		// 预留
   assign irq_lines[15]    = 1'b0;		// 保留：0x10 的"无挂起"返回码

endmodule
