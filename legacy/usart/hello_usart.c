#define UART_DIV_DEFAULT 0
#include "../../devices/std-uart/uart.h"

void print(char *str)
{
	char *p = str;
	while (*p)
		uart_putc(*p++);
}

void main(void)
{
	uart_init();
	while (1)
		print("hello world\n");
}
