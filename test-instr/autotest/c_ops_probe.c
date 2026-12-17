
#define RES(i)   (*(volatile unsigned int *)(0x1000u + 4u * (i)))
#define DONE     (*(volatile unsigned int *)0x0FFCu)

/* 全部 volatile：避免 QBE 把"写进去再读回来"优化成直接转发常量，
 * 那样 storeh/loadsh 的合成序列根本没被执行。 */
static volatile unsigned short g_u16     = 0x1234u;
static volatile short          g_s16     = -2;
static volatile short          g_s16_min = (short)-32768;	/* 0x8000 */
static volatile short          g_s16_max = (short)32767;	/* 0x7FFF */

/* 指针参数：保证 loadsh/storeh 的地址走 **RTmp（寄存器）** 形式，
 * 而不是被 cproc 折成一个 @g_s16 全局地址常量。 */
static int  read_s16 (volatile short *p)        { return (int)(*p); }
static void write_s16(volatile short *p, short v) { *p = v; }

static volatile signed char g_s8 = -1;
static volatile char        g_c8 = (char)0xA5;	/* cproc 的 plain char 是无符号 */

static int read_s8(volatile signed char *p) { return (int)(*p); }

/* v 在 storeh 之后仍被使用：后端合成全局 storeh 时不能把 data 寄存器
 * 就地右移掉（会破坏返回值）。 */
static short keep_s16(short v) { g_s16 = v; return v; }

void main(void)
{
	volatile int neg = -32;
	volatile int pos = 100;
	unsigned short v;

	*((volatile unsigned int *)0x0FFC) = 0;

	/* 1. loaduh：从全局读无符号 16 位（高字节 0x12，低字节 0x34） */
	v = g_u16;
	RES(0) = v;

	/* 2. storeh + loaduh：写 0xABCD 再读回（0xAB 必须是 0x00AB，不能带符号扩展） */
	g_u16 = 0xABCDu;
	RES(1) = g_u16;

	/* 3. sar：负数右移必须补 1 */
	RES(2) = (unsigned int)(neg >> 3);	/* -4  = 0xFFFFFFFC */
	RES(3) = (unsigned int)(neg >> 1);	/* -16 = 0xFFFFFFF0 */
	RES(4) = (unsigned int)(neg >> 31);	/* -1  = 0xFFFFFFFF */
	RES(5) = (unsigned int)(neg >> 0);	/* n=0 边界：原值 0xFFFFFFE0 */

	/* 4. 正数右移（确认没有把正数也填成 1） */
	RES(6) = (unsigned int)(pos >> 3);	/* 12 = 0x0000000C */

	/* 5. 组合：算术右移的结果再经 16 位存储往返 */
	g_u16 = (unsigned short)(neg >> 4);	/* 0xFFFFFFFE 截成 0xFFFE */
	RES(7) = g_u16;

	/* 6. loadsh：有符号 16 位读（全局地址） */
	RES(8)  = (unsigned int)g_s16;		/* -2    -> 0xFFFFFFFE */
	RES(9)  = (unsigned int)g_s16_min;	/* -32768-> 0xFFFF8000 */
	RES(10) = (unsigned int)g_s16_max;	/* 32767 -> 0x00007FFF */

	/* 7. storeh 负数（全局地址）+ loadsh（寄存器地址） */
	g_s16 = (short)neg;			/* storeh：CAddr 形式 */
	RES(11) = (unsigned int)read_s16(&g_s16);	/* loadsh：RTmp 形式 */

	/* 8. loadsh 的栈槽地址形式（局部 short） */
	{
		volatile short loc = -3;
		RES(12) = (unsigned int)loc;	/* -3    -> 0xFFFFFFFD */
	}

	/* 9. storeh + loadsh 的寄存器地址形式（通过指针参数） */
	write_s16(&g_s16, (short)neg);		/* storeh：RTmp 形式 */
	RES(13) = (unsigned int)read_s16(&g_s16);	/* loadsh：RTmp 形式 */

	/* 10. extsh：int 0x8000 -> short -> int（QBE 的 extsh，不是 loadsh） */
	{
		volatile int xv = 0x00008000;
		RES(14) = (unsigned int)(int)(short)xv;	/* 0xFFFF8000 */
	}

	/* 11. 负 short 参与算术：符号必须保留 */
	RES(15) = (unsigned int)(g_s16 >> 1);	/* -16 -> 0xFFFFFFF0 */

	/* 12. storeh 全局之后 data 寄存器仍被使用（检查合成不破坏它） */
	RES(16) = (unsigned int)keep_s16((short)-7);	/* -7 -> 0xFFFFFFF9 */

	/* 13. loadsb：有符号 char 读（lb 是零扩展，后端补符号位） */
	RES(17) = (unsigned int)g_s8;			/* -1   -> 0xFFFFFFFF */

	g_s8 = (signed char)-128;			/* storeb 负数 */
	RES(18) = (unsigned int)g_s8;			/* -128 -> 0xFFFFFF80 */
	RES(19) = (unsigned int)read_s8(&g_s8);		/* RTmp 地址 */

	/* 14. storeb + loadsb 往返 */
	g_s8 = (signed char)-2;
	RES(20) = (unsigned int)read_s8(&g_s8);		/* -2   -> 0xFFFFFFFE */

	/* 15. extsb：int 0x80 -> signed char -> int */
	{
		volatile int xb = 0x00000080;
		RES(21) = (unsigned int)(int)(signed char)xb;	/* 0xFFFFFF80 */
	}

	/* 16. plain char 在 cproc 里是无符号：必须零扩展 */
	RES(22) = (unsigned int)g_c8;			/* 0xA5 -> 0x000000A5 */

	/* 17. 变量移位量：QBE 的 sar 用寄存器做移位量 -> R 型 sra */
	{
		volatile int sh = 3;
		RES(23) = (unsigned int)(neg >> sh);	/* -32 >> 3 = -4 */
	}

	/* 18. 逻辑立即数：andi / ori / xori（常量装得进 sximm16 的符号扩展时，
	 *     后端应发 0x0A/0x0B/0x0C，而不是 li gp + 寄存器 and/or/xor） */
	{
		volatile unsigned int lv = 0x12345678u;
		RES(24) = lv & 0x000000FFu;	/* andi 0xFF -> 0x00000078 */
		RES(25) = lv | 0x0000000Fu;	/* ori  0x0F -> 0x1234567F */
		RES(26) = lv ^ 0x0000000Fu;	/* xori 0x0F -> 0x12345677 */
	}

	*((volatile unsigned int *)0x0FFC) = 0xC0DEu;

	for (;;) {
	}
}
