#define usart1_data *(volatile char*)0x10400
#define usart1_cfg  *(volatile char*)0x10401
#define uint32_t unsigned int


uint32_t print(char* str)
{
     char* p = str, t = 0;
  while(t = *p++)
    usart1_data = t;
     return p - str;
  
}
/*
uint32_t scan(char *buf)
{
     char t = 0, *p = buf;
     while(t = usart1_data)
	  *p++ = t;
     return p - buf;
}
*/

void main()
{
  usart1_cfg = 0;
  char *buf = (char*)0x2000;
  while(1)
  {
       print("hello");
  }
}
