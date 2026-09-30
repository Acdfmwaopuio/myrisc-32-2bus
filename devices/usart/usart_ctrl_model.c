typedef struct usart_ctrl
{
  uint8_t data_buffer;
  union{
    struct {
      uint8_t clk_sw :1;
      uint8_t tx_done :1;
      uint8_t rx_req :1;
      uint8_t rsv :5;
    }fields;
    uint8_t u8;
  }stat_cfg_reg;
}uc_t;

// 新内存图：usart1 在 0xFFFF_F400（doc/dma-design.md §3），即从 r0 出发偏移 -0x0C00
uc_t uc = *(uc_t*)(-0x0C00);
