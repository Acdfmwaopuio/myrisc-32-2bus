#include <stdarg.h>

// 新内存图：usart1 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00
#define usart1_data *(char*)(-0x0C00)
#define usart1_cfg  *(char*)(-0x0C00 + 1)

void print(char* str)
{
     char* p = str, tmp = 0;
     while(tmp = *p++)
	  usart1_data = tmp;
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
