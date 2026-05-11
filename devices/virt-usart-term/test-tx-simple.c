#define usart1_data *(char*)0x10400
#define usart1_cfg  *(char*)0x10401

void print(char* str)
{
  char* p = str;
  while(*p)
    usart1_data = *p++;
}

void main()
{
  usart1_cfg = 0;
  const char* msg = "hello world\n";
  while(1)
    {
      //print(msg);
      usart1_data = 'h';
    }
}
