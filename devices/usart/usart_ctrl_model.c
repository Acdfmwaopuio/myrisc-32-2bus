#define char uint8_t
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

uc_t uc = *(uc_t*)(0x10000+0x400);

void main()
{
  uc.data_buffer.u8 = 0;
}
