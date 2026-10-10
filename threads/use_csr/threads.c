#include "threads.h"
#include "uart.h"

// 两条线程长得一模一样，只差字母和忙等长度 —— 这样输出里的交错**只能**来自
// 时间片抢占，不会跟"两条线程干了不同的事"混起来。
//
// status 故意**不加 volatile**：整条循环都在用它，编译器会把它放进寄存器
// （或者放它自己的栈），两者都在**本条线程的寄存器组/栈**里。而我们的 ISR
// 一条寄存器都不存、一个字节栈也不碰（见 tm_arch.asm）—— 现场全是靠"切组"
// 保住的。所以"每条线程的字母严格交替"就是"现场真没丢"的物证：
// test-instr/autotest/use_csr_tb.v 钉的正是这一条。
//
// delay 加 volatile 是为了别让编译器把空循环优化掉。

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
