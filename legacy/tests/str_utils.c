#include <stdarg.h>

#define usart1_data *(volatile char*)0x10400
#define usart1_cfg  *(volatile char*)0x10401

void print(char* str) {
    while(*str) usart1_data = *str++;
}

char* __itoa(unsigned int num)
{     
    char *buf = (char*)0xE000, *buf2 = (char*)0xE100,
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

unsigned int __atoi(char* str)
{
     unsigned int temp = 0;
     char *p = str, ch = 0;
     while(ch = *p++ )
	  temp = temp * 10 + (ch - '0');	  
     return temp;
}

void main()
{
     usart1_cfg = 0;
       
     char* buf = __itoa((void*)__atoi);
     print(buf);
     
     while(1);
}
