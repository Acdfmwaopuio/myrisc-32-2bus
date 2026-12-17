#ifndef MYRISC32_DBG_CON_H
#define MYRISC32_DBG_CON_H

/* 汇编写的那一个原语（devices/dbg-con/dbg_con.s）。c ∈ [0,255] 才算数。 */
extern void dbg_putc(int c);

#ifndef DBG_CON_NO_FMT

/* 发一个 C 字符串。'\n' 不会自动变成 "\r\n" —— 串口终端要回车就自己发。 */
static void dbg_puts(const char *s)
{
	while (*s)
		dbg_putc((int)*s++);
}

/* 半字节（0-f），小写 */
static void dbg_hex4(unsigned int d)
{
	d = d & 0xFu;
	if (d < 10u) dbg_putc('0' + (int)d);
	else         dbg_putc('a' + (int)d - 10);
}

/* 定宽十六进制，digits 个半字节（不足补前导 0）。dbg_hex(0xDEAD, 4) = "dead" */
static void dbg_hex(unsigned int v, int digits)
{
	int i;
	for (i = (digits << 2) - 4; i >= 0; i = i - 4)
		dbg_hex4((v >> i) & 0xFu);
}

/* 无符号十进制。默认构建把乘除单元裁掉了，所以用 (p<<3)+(p<<1) 拼 ×10 —— 与
 * devices/std-uart/uart.h 的 `uart_dec` 同一套写法，别手滑改成 `*10`。 */
static void dbg_dec(unsigned int u)
{
	unsigned int pw[10];
	int np = 0;
	unsigned int p = 1, hi;
	int d;

	while (1) {
		pw[np++] = p;
		hi = (p << 3) + (p << 1);	/* p * 10 */
		if (hi > u || hi < p || np >= 10)
			break;
		p = hi;
	}
	while (np) {
		p = pw[--np];
		d = 0;
		while (u >= p) {
			u = u - p;
			d = d + 1;
		}
		dbg_putc('0' + d);
	}
}

/* 带符号十进制 */
static void dbg_dec_signed(int v)
{
	if (v < 0) {
		dbg_putc('-');
		dbg_dec(~(unsigned int)v + 1u);
	} else {
		dbg_dec((unsigned int)v);
	}
}

/* `xx xx xx ...`（小写、空格分隔） */
static void dbg_hexbuf(const unsigned char *p, int n)
{
	int i;
	for (i = 0; i < n; i = i + 1) {
		dbg_hex((unsigned int)p[i], 2);
		if (i + 1 < n)
			dbg_putc(' ');
	}
}

#endif /* !DBG_CON_NO_FMT */

#endif /* MYRISC32_DBG_CON_H */
