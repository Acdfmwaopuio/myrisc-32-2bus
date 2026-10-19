/*=============================================================================
 * dbg_con.h -- 调试控制台（P3.5）的软件侧：程序往调试终端打字符
 *
 *   #include "../devices/dbg-con/dbg_con.h"        // 路径按程序自己的位置写
 *
 *   dbg_puts("hello\r\n");
 *   dbg_hex(0xDEAD, 4);                          // "dead"
 *   dbg_dec(12345);                              // "12345"
 *
 * 它是什么
 * --------
 *   程序 -> 主机的**调试输出通道**：字符走 CSR 15，由 DM 经调试 UART
 *   （pin 69/70，板载 USB 串口）发给主机，主机的 `con` / `c wait` 会把它们
 *   打印出来。所以**不需要再给 uart1（pin 73/74）插一根线**。
 *
 *   它**不是**用户 UART 的替代品：没有输入方向（`uart_getc` 那套仍然用
 *   uart1）、不追求速度、没有 FIFO。就像 gdb 的日志输出 —— 只用来调试。
 *
 * 契约（RTL: rtl-design/cpu_2bus_ver.v、tops/dbg/dbg.v；主机: tops/dbg/dbg_host.py）
 * ------------------------------------------------------------------------------
 *   CSR 15（csrr / csrrw 的号 = R[rs2] + sext12(offset)，这里 rs2 = r0）
 *     读 bit0 = 1 ：上一个字符已被主机取走，可以写下一个
 *     写 低 8 位  ：一个字符
 *   CSR 15 在 CPU 内部是"未实现的号"：读回只有 bit0，写不动任何架构状态。
 *
 * 速度 / 丢字符（这是设计选择，不是 bug）
 * --------------------------------------
 *   没有 FIFO，每发一个字符要等主机把它取走（通常几 ms，取决于主机轮询）。
 *   所以打印期间目标会被拖慢 —— 例如一行 40 个字符约 0.1s。
 *   · 没人在看（主机没 attach、或 attach 了但没在 `con` 里）：DM 让 ready 恒 1，
 *     字符直接丢、**不拖慢程序**（丢弃计数可以在主机的 `con`/`stat` 里看到）；
 *   · 主机中途掉线：dbg_putc 有约几十 ms 的有界等待，超时就丢掉这个字符，
 *     **绝不会把目标挂死**。
 *
 * 代码大小
 * --------
 *   cproc **不做死代码消除**：头文件里的 static 函数只要被 include 就会编出来，
 *   哪怕没调用。只要 putc 就 `#define DBG_CON_NO_FMT` 再 include，能省几百字节。
 *   实现本体（dbg_putc）在 dbg_con.s，由 boot/mkboot.sh / boot/mkexe.sh 自动链进来。
 *===========================================================================*/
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
