
#include "../../devices/std-uart/uart.h"
#include "../../stdlib/stdint.h"

static int fails;
static int total;

static void chk(const char *name, uint32_t got, uint32_t exp)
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
volatile int32_t  vi;
volatile int32_t  vsh;
volatile int8_t   sc;
volatile uint8_t  uc;
volatile int16_t  ss;
volatile uint16_t us;
volatile int32_t  varr[4];

int main(void)
{
	uart_init();
	uart_puts("\r\n=== board ISA test (HW instructions) ===\r\n");

	/* stdint.h 宽度自检（编译期常量，板上再核一遍） */
	chk("sizeof int8_t ", (uint32_t)sizeof(int8_t),   1);
	chk("sizeof uint8_t", (uint32_t)sizeof(uint8_t),  1);
	chk("sizeof int16_t", (uint32_t)sizeof(int16_t),  2);
	chk("sizeof uint16_t",(uint32_t)sizeof(uint16_t), 2);
	chk("sizeof int32_t", (uint32_t)sizeof(int32_t),  4);
	chk("sizeof uint32_t",(uint32_t)sizeof(uint32_t), 4);

	/* srai：算术右移，常数移位量 */
	vi = -32;
	chk("srai -32>>3  ", (uint32_t)(vi >> 3),  0xFFFFFFFCu);
	chk("srai -32>>1  ", (uint32_t)(vi >> 1),  0xFFFFFFF0u);
	chk("srai -32>>31 ", (uint32_t)(vi >> 31), 0xFFFFFFFFu);
	vi = 0x40000000;
	chk("srai +>>4    ", (uint32_t)(vi >> 4),  0x04000000u);

	/* sra：算术右移，寄存器移位量 */
	vi = -32;
	vsh = 3;
	chk("sra  -32>>sh3", (uint32_t)(vi >> vsh), 0xFFFFFFFCu);
	vsh = 0;
	chk("sra  -32>>sh0", (uint32_t)(vi >> vsh), 0xFFFFFFE0u);

	/* lb：有符号字节加载 */
	sc = -2;
	chk("lb   -2      ", (uint32_t)(int32_t)sc, 0xFFFFFFFEu);
	sc = (int8_t)-128;
	chk("lb   -128    ", (uint32_t)(int32_t)sc, 0xFFFFFF80u);
	sc = 127;
	chk("lb   127     ", (uint32_t)(int32_t)sc, 0x0000007Fu);

	/* lbu：零扩展字节加载 */
	uc = 0xA5;
	chk("lbu  0xA5    ", (uint32_t)uc, 0x000000A5u);
	uc = 0xFF;
	chk("lbu  0xFF    ", (uint32_t)uc, 0x000000FFu);

	/* lh：有符号半字加载 */
	ss = -2;
	chk("lh   -2      ", (uint32_t)(int32_t)ss, 0xFFFFFFFEu);
	ss = (int16_t)-32768;
	chk("lh   -32768  ", (uint32_t)(int32_t)ss, 0xFFFF8000u);
	ss = 32767;
	chk("lh   32767   ", (uint32_t)(int32_t)ss, 0x00007FFFu);

	/* lhu：零扩展半字加载 */
	us = 0xABCD;
	chk("lhu  0xABCD  ", (uint32_t)us, 0x0000ABCDu);
	us = 0xFFFF;
	chk("lhu  0xFFFF  ", (uint32_t)us, 0x0000FFFFu);

	/* sh：半字写（再 lh 读回；-3 用来抓高半字被写坏） */
	ss = 0x1234;
	chk("sh/lh 0x1234 ", (uint32_t)(int32_t)ss, 0x00001234u);
	ss = -3;
	chk("sh/lh -3     ", (uint32_t)(int32_t)ss, 0xFFFFFFFDu);

	/* sb + lbu / sb + lb 回读 */
	uc = 0x5A;
	chk("sb/lbu 0x5A  ", (uint32_t)uc, 0x0000005Au);
	sc = -7;
	chk("sb/lb  -7    ", (uint32_t)(int32_t)sc, 0xFFFFFFF9u);

	/* sextb / sexth：显式截断再符号扩展 */
	vi = 0x80;
	chk("sextb 0x80   ", (uint32_t)(int32_t)(int8_t)vi, 0xFFFFFF80u);
	vi = 0x7F;
	chk("sextb 0x7F   ", (uint32_t)(int32_t)(int8_t)vi, 0x0000007Fu);
	vi = 0x8000;
	chk("sexth 0x8000 ", (uint32_t)(int32_t)(int16_t)vi, 0xFFFF8000u);
	vi = 0x7FFF;
	chk("sexth 0x7FFF ", (uint32_t)(int32_t)(int16_t)vi, 0x00007FFFu);

	/* 指针（寄存器基址）路径，顺带 sw/lw 自检 */
	varr[0] = 0xDEADBEEF;
	chk("sw/lw        ", (uint32_t)varr[0], 0xDEADBEEFu);

	/* andi / ori / xori：常量逻辑走立即数形式（0x0A/0x0B/0x0C）
	 * 需要 2026-10-18 之后重新综合的比特流（见文件头说明）。 */
	vi = 0x12345678;
	chk("andi 0xFF    ", (uint32_t)(vi & 0x000000FF), 0x00000078u);
	chk("ori  0x0F    ", (uint32_t)(vi | 0x0000000F), 0x1234567Fu);
	chk("xori 0x0F    ", (uint32_t)(vi ^ 0x0000000F), 0x12345677u);

	/* 汇总 */
	uart_puts("BOARD ISA TEST: ");
	uart_dec((uint32_t)(total - fails));
	uart_puts(" PASS, ");
	uart_dec((uint32_t)fails);
	uart_puts(" FAIL\r\n");
	if (fails == 0)
		uart_puts("RESULT: PASS\r\n");
	else
		uart_puts("RESULT: FAIL\r\n");

	while (1) {
	}
	return 0;
}
