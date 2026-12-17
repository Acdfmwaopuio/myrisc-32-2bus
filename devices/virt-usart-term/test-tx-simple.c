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
