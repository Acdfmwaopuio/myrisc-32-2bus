#include <stdarg.h>

#define usart1_data *(char*)0x10400
#define usart1_cfg  *(char*)0x10401

void __sprintf(char* dst, char* fmt, ...)
{
  va_list ap;
  char *ip = fmt, *op = dst,
    temp = 0;
  va_start(ap, fmt);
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
      else
	*op++ = temp;
    }
  *op = '\0';
  va_end(ap);
}

void print(char* str)
{
  char* p = str;
  while(*p)
    usart1_data = *p++;
}

int main()
{
  char buf[16];
  
  __sprintf(buf, "hello %s\n", "world");

  print(buf);
  
  return 0;
}
