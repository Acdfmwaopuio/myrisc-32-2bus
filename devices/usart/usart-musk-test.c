#define uint8_t unsigned char


#define usart_base_addr 0x10400
#define usart_data_buffer_addr usart_base_addr
#define usart_ctrl_reg_addr (usart_base_addr + 1)

#define dbuf *(uint8_t*)usart_data_buffer_addr
#define ctreg *(uint8_t*)usart_ctrl_reg_addr

void main()
{
  
  uint8_t read, set;

  ctreg = set;
  read = dbuf;
}
