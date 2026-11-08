//=============================================================================
// uart_dev（片上串口）的 C 侧寄存器模型
//
// 对应 RTL：devices/std-uart/uart_dev.v
// 基址 0xFFFF_F400（doc/dma-design.md §3），即从 r0 出发偏移 -0x0C00。
//
// ⚠ 与旧的 usart_ctrl **不兼容**。旧的是 8 位宽：
//     +0 = data，+1 = cfg(clk_sw / tx_done / rx_req)
//   新的是 32 位寄存器：
//     +0x00 DATA   写 = 入 TX FIFO（要求 tx_ready）；读 = 从 RX FIFO 取一个
//     +0x04 DIV    波特分频，位周期 = DIV + 1 个 clk（复位 116）
//     +0x08 STAT   只读，见下
//
// 为什么要 DIV 寄存器而不是 parameter：综合后实际时钟会变（13.5MHz / 27MHz /
// nextpnr 报的 fmax），写死在 parameter 里换个时钟就得重出比特流。
//   13.5MHz / 115200 -> 116      27MHz / 115200 -> 233
//=============================================================================
typedef struct uart_dev
{
  uint32_t data;                // +0x00 写 = 入 TX FIFO，读 = 从 RX FIFO 收（空则读回 0）

  uint32_t div;                 // +0x04 位周期 = div + 1 个 clk

  union {                       // +0x08 只读状态
    struct {
      uint32_t tx_ready :1;     // bit0  TX FIFO 未满，可以写 data
      uint32_t rx_req   :1;     // bit1  RX FIFO 非空，可以读（也是 DMA 的 DREQ）
      uint32_t tx_busy  :1;     // bit2  正在发一帧
      uint32_t rx_full  :1;     // bit3  RX FIFO 满，**再来的字节会被丢弃**
      uint32_t rx_empty :1;     // bit4  RX FIFO 为空
      uint32_t rsv      :27;
    } fields;
    uint32_t u32;
  } stat;

  uint32_t rsvd;                // +0x0C 保留，读回 0
} uart_dev_t;

uart_dev_t uart1 = *(uart_dev_t*)(-0x0C00);
