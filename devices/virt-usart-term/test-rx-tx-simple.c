// 新内存图：usart1 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00
#define usart1_data *(volatile char*)(-0x0C00)
#define usart1_cfg  *(volatile char*)(-0x0C00 + 1)
#define uint32_t unsigned int

uint32_t print(char* str)
{
     char* p = str, t = 0;
  while(t = *p++)
    usart1_data = t;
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
     char t = 0, *p = buf;
     while(t = usart1_data)
	  *p++ = t;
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
  usart1_cfg = 0;
  char* buf = (char*)0x2000;
  while(1)
  {
       scan(buf);
       print(buf);
  }
}
