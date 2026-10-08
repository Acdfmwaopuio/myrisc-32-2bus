#include "threads.h"
#include "uart.h"

void th0(void)
{
     volatile uint32_t status = 0, delay = 0;
     while(1)
     {
	  uart_puts(status ? "A" : "B");
     	  uart_puts("\r\n");
	  delay = th0_delay;
	  while(delay--);
	  status = status ? 0 : 1;
     }
}

void th1(void)
{
     volatile uint32_t status = 0, delay = 0;
     while(1)
     {
	  uart_puts(status ? "C" : "D");
     	  uart_puts("\r\n");
	  delay = th1_delay;
	  while(delay--);
	  status = status ? 0 : 1;
     }
}
