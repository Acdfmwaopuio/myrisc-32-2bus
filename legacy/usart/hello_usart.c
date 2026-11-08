/* hello_usart.c -- 最小串口程序：一直往用户串口打 "hello world"
 *
 * 寄存器细节都收在 devices/std-uart/uart.h 里。这里以前自己抄了一份，
 * 而且 DATA 用的是**字节**指针 —— 同一份寄存器被写成了两种口径
 * （uart_dev 是按 addr[4:2] 译码的 32 位寄存器，写字节只动低 8 位，
 * 虽然能用，但和别的程序对不上，排查时先得怀疑这一点）。
 *
 * 仿真里用 DIV=0：位周期 1 拍，配合"一个时钟一位"的 virt_term 正好。
 * 真机上要按实际时钟定：13.5MHz/115200 -> 116，27MHz/115200 -> 233（默认）。
 */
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
