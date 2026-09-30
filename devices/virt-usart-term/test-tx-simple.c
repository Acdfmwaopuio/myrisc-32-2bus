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

void print(char* str);

void main()
{
  uart1_div = UART_DIV_SIM;
  char* msg = "hello world\n";
  while(1)print(msg);
}

void print(char* str)
{
  char* p = str;
  while(*p)
    uart1_data = *p++;
}
