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
