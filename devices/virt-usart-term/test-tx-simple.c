// 新内存图：usart1 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00
#define usart1_data *(volatile char*)(-0x0C00)
#define usart1_cfg  *(volatile char*)(-0x0C00 + 1)

void print(char* str);

void main()
{
  usart1_cfg = 0;
  char* msg = "hello world\n";
  while(1)print(msg);
}

void print(char* str)
{
  char* p = str;
  while(*p)
    usart1_data = *p++;
}
