/*=============================================================================
 * board_isa_test.c -- 在**真板**上验证新 ISA 的硬件指令
 *
 * 覆盖：srai / sra / lb / lbu / lh / lhu / sh / (sb、sw、lw 顺带) / sextb / sexth
 *
 * 为什么单独有这个文件
 * --------------------
 *   c_ops_probe.c + c_ops_tb.v 是在**仿真**里比内存（tb 逐字核对）；这个文件
 *   是在**综合后的比特流**上跑，结果从**用户串口**打出来，一眼能看谁错：
 *
 *     python3 tops/dbg/dbg_host.py --prog test-instr/autotest/board_isa_test.c \
 *             --no-run
 *     # 然后看用户串口（板上 CH340 = /dev/ttyUSB0 @115200）
 *
 *   比特流必须是带 `-D USE_USART` 的（make full / 或 user_flags 里带上），
 *   否则 uart_dev 不在设计里，uart_putc 的 `while (!tx_ready)` 会死等
 *   （见 devices/std-uart/uart.h 头注释）。
 *
 * 写法要点：被测量的变量全部 volatile，防止 cproc/qbe 在编译期把常量折掉，
 *   那样真正被测的 ALU/访存指令根本没发出来。
 *=============================================================================*/

#include "../../devices/std-uart/uart.h"

static int fails;
static int total;

static void chk(const char *name, unsigned int got, unsigned int exp)
{
	total = total + 1;
	uart_puts(name);
	uart_puts(" got=");
	uart_hex(got, 8);
	if (got == exp) {
		uart_puts("  PASS\r\n");
	} else {
		fails = fails + 1;
		uart_puts("  FAIL exp=");
		uart_hex(exp, 8);
		uart_puts("\r\n");
	}
}

/* 全部 volatile：让每条被测指令都真的发出来 */
volatile int            vi;
volatile int            vsh;
volatile signed char    sc;
volatile unsigned char  uc;
volatile short          ss;
volatile unsigned short us;
volatile int            varr[4];

int main(void)
{
	uart_init();
	uart_puts("\r\n=== board ISA test (HW instructions) ===\r\n");

	/* ---- srai：算术右移，常数移位量 ---- */
	vi = -32;
	chk("srai -32>>3  ", (unsigned int)(vi >> 3),  0xFFFFFFFCu);
	chk("srai -32>>1  ", (unsigned int)(vi >> 1),  0xFFFFFFF0u);
	chk("srai -32>>31 ", (unsigned int)(vi >> 31), 0xFFFFFFFFu);
	vi = 0x40000000;
	chk("srai +>>4    ", (unsigned int)(vi >> 4),  0x04000000u);

	/* ---- sra：算术右移，寄存器移位量 ---- */
	vi = -32;
	vsh = 3;
	chk("sra  -32>>sh3", (unsigned int)(vi >> vsh), 0xFFFFFFFCu);
	vsh = 0;
	chk("sra  -32>>sh0", (unsigned int)(vi >> vsh), 0xFFFFFFE0u);

	/* ---- lb：有符号字节加载 ---- */
	sc = -2;
	chk("lb   -2      ", (unsigned int)(int)sc, 0xFFFFFFFEu);
	sc = (signed char)-128;
	chk("lb   -128    ", (unsigned int)(int)sc, 0xFFFFFF80u);
	sc = 127;
	chk("lb   127     ", (unsigned int)(int)sc, 0x0000007Fu);

	/* ---- lbu：零扩展字节加载 ---- */
	uc = 0xA5;
	chk("lbu  0xA5    ", (unsigned int)uc, 0x000000A5u);
	uc = 0xFF;
	chk("lbu  0xFF    ", (unsigned int)uc, 0x000000FFu);

	/* ---- lh：有符号半字加载 ---- */
	ss = -2;
	chk("lh   -2      ", (unsigned int)(int)ss, 0xFFFFFFFEu);
	ss = (short)-32768;
	chk("lh   -32768  ", (unsigned int)(int)ss, 0xFFFF8000u);
	ss = 32767;
	chk("lh   32767   ", (unsigned int)(int)ss, 0x00007FFFu);

	/* ---- lhu：零扩展半字加载 ---- */
	us = 0xABCD;
	chk("lhu  0xABCD  ", (unsigned int)us, 0x0000ABCDu);
	us = 0xFFFF;
	chk("lhu  0xFFFF  ", (unsigned int)us, 0x0000FFFFu);

	/* ---- sh：半字写（再 lh 读回；-3 用来抓高半字被写坏）---- */
	ss = 0x1234;
	chk("sh/lh 0x1234 ", (unsigned int)(int)ss, 0x00001234u);
	ss = -3;
	chk("sh/lh -3     ", (unsigned int)(int)ss, 0xFFFFFFFDu);

	/* ---- sb + lbu / sb + lb 回读 ---- */
	uc = 0x5A;
	chk("sb/lbu 0x5A  ", (unsigned int)uc, 0x0000005Au);
	sc = -7;
	chk("sb/lb  -7    ", (unsigned int)(int)sc, 0xFFFFFFF9u);

	/* ---- sextb / sexth：显式截断再符号扩展 ---- */
	vi = 0x80;
	chk("sextb 0x80   ", (unsigned int)(int)(signed char)vi, 0xFFFFFF80u);
	vi = 0x7F;
	chk("sextb 0x7F   ", (unsigned int)(int)(signed char)vi, 0x0000007Fu);
	vi = 0x8000;
	chk("sexth 0x8000 ", (unsigned int)(int)(short)vi, 0xFFFF8000u);
	vi = 0x7FFF;
	chk("sexth 0x7FFF ", (unsigned int)(int)(short)vi, 0x00007FFFu);

	/* ---- 指针（寄存器基址）路径，顺带 sw/lw 自检 ---- */
	varr[0] = 0xDEADBEEF;
	chk("sw/lw        ", (unsigned int)varr[0], 0xDEADBEEFu);

	/* ---- 汇总 ---- */
	uart_puts("BOARD ISA TEST: ");
	uart_dec((unsigned int)(total - fails));
	uart_puts(" PASS, ");
	uart_dec((unsigned int)fails);
	uart_puts(" FAIL\r\n");
	if (fails == 0)
		uart_puts("RESULT: PASS\r\n");
	else
		uart_puts("RESULT: FAIL\r\n");

	while (1) {
	}
	return 0;
}
