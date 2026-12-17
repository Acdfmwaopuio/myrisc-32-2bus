#include "threads.h"
#include "uart.h"


void th0(void)
{
     volatile uint32_t delay;
     uint32_t status = 0;
     while(1)
     {
	  uart_putc(status ? 'A' : 'B');
	  uart_puts("\r\n");
	  delay = TH0_LOOPS;
	  while(delay--);
	  status = status ? 0 : 1;
     }
}

void th1(void)
{
     volatile uint32_t delay;
     uint32_t status = 0;
     while(1)
     {
	  uart_putc(status ? 'C' : 'D');
	  uart_puts("\r\n");
	  delay = TH1_LOOPS;
	  while(delay--);
	  status = status ? 0 : 1;
     }
}
