#include <stdarg.h>

#define uart1_data  *(char*)(-0x0C00)
#define uart1_div   *(unsigned int*)(-0x0C00 + 4)
#define uart1_stat  *(unsigned int*)(-0x0C00 + 8)

// 仿真里用 DIV=0：位周期 1 拍，配合"一个时钟一位"的 virt_term 正好。
// 真机上要按实际时钟写：13.5MHz/115200 -> 116，27MHz/115200 -> 233。
#define UART_DIV_SIM 0

void print(char* str)
{
     char* p = str, tmp = 0;
     while(tmp = *p++)
	  uart1_data = tmp;
}

void __sprintf(char* dst, char* fmt, ...)
{
     va_list ap;
     char *ip = fmt, *op = dst,
	  temp = 0;
     va_start(ap, fmt);
     print("prtf.while");
     while(temp = *ip++)
     {
	  if(temp == '%')
	       switch(temp = *ip++)
	       {
	       case '%': { *op++ = '%'; break; }
	       case 's':
	       {
		    char *s = va_arg(ap, char*);
		    while(*s) *op++ = *s++;
		    break;
	       }
	       default: { *op++ = temp; break; }
	       }
	  else *op++ = temp; 
     }
     *op = '\0';
     va_end(ap);
}

void main()
{
     char *buf = (char*)0x2000;
  
     __sprintf(buf, "%% format %s %s %s %s %s", "arg1", "arg2", "arg3", "arg4", "arg5");
     
     print(buf);
     while(1);
  
}
