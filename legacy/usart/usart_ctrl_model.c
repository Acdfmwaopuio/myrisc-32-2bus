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
