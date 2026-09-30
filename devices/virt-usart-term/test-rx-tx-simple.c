// 新内存图：片上串口 uart_dev 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00。
//
// ⚠ 寄存器布局是 32 位的（devices/std-uart/uart_dev.v）：
//     +0x00 DATA 写=发一个字节（要求 tx_ready） 读=从 RX FIFO 取一个
//     +0x04 DIV  位周期 = DIV+1 个 clk（复位 116 = 13.5MHz 下 115200）
//     +0x08 STAT bit0 tx_ready / bit1 rx_req / bit2 tx_busy / bit3 rx_full / bit4 rx_empty
//   DIV 一定要写**字**（32 位），别用 char —— 只写低字节会让高字节成为不确定值。
#define uart1_data  *(volatile char*)(-0x0C00)
#define uart1_div   *(volatile unsigned int*)(-0x0C00 + 4)
#define uart1_stat  *(volatile unsigned int*)(-0x0C00 + 8)

// 仿真里用 DIV=0：位周期 1 拍，配合"一个时钟一位"的 virt_term 正好。
// 真机上要按实际时钟写：13.5MHz/115200 -> 116，27MHz/115200 -> 233。
#define UART_DIV_SIM 0
#define uint32_t unsigned int
// STAT 里的 rx_req：置位才表示 FIFO 里有数据可读
#define UART_RX_REQ 0x2u

uint32_t print(char* str)
{
     char* p = str, t = 0;
  while(t = *p++)
    uart1_data = t;
     return p - str;
  
}

void strdel(char *buf)
{
     char *p = buf;
     while(*p)*p++ = 0;
}

uint32_t scan(char *buf)
{
     //清理残留
     strdel(buf);
     char *p = buf;
     // ⚠ 旧代码是"读到 0 就停"，那样数据里的 0x00 会被当成结束符。
     //   新设备有 STAT.rx_req，按它来判断"还有没有数据"更准。
     while(uart1_stat & UART_RX_REQ)
	  *p++ = uart1_data;
     *p = 0;
     return p - buf;
}

char* __itoa(unsigned int num)
{     
    char *buf = (char*)0x3000, *buf2 = (char*)0x3100,
	 *p = buf, *p2 = buf2;
    
	 do
	 {
	      *p++ = '0' + (num % 10);
	      num /= 10;
	 }
	 while(num);
    *p = 0;
    p--;
    while(*p)*p2++ = *p--;
    *p2 = 0;
    
    return buf2;
}

void main()
{
  uart1_div = UART_DIV_SIM;
  char* buf = (char*)0x2000;
  while(1)
  {
       scan(buf);
       print(buf);
  }
}
