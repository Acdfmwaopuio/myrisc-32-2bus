#include "stdint.h"
#include "dbg-con/dbg_con.h"
void main()
{
     const uint32_t __reload = 562500; //软件1s延迟
     while(1)
     {
	  uint32_t delay = __reload;
	  dbg_puts("hello world \n\r");
	  while(delay--);
     }
}
