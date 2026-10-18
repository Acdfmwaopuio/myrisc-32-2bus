/*=============================================================================
 * c_ops_probe.c -- 后端新增操作的**语义自检**（不是"能编过"就算）
 *
 * 被测的东西（2026-10：ISA 补齐了硬件加载/符号扩展/算术右移）：
 *   1. `unsigned short` 读：QBE 的 loaduh -> `lhu`
 *   2. `short` 读（有符号）：QBE 的 loadsh -> `lh`
 *   3. 16 位写：QBE 的 storeh -> `sh`
 *   4. `signed char` 读 / 8→32 扩展：loadsb -> `lb`；extsb -> `sextb`
 *   5. 16→32 符号扩展：extsh -> `sexth`
 *   6. 有符号整数 `>>`：常数 -> `srai`，变量移位量 -> `sra`
 *   7. plain char 零扩展：loadub -> `lbu`
 *
 * 为什么必须有这个测试
 * --------------------
 *   这些地方都是"**能编过**但**可能算错**"的典型：16 位访问如果符号扩展没处理
 *   对，0x80xx 会变成 0xFFFF80xx；算术右移如果忘了填符号位，-32>>3 会得到
 *   0x1FFFFFFC。编译通过、汇编通过、链接通过，只有跑起来才看得出来。
 *
 * 判据：程序把结果写成 8 个字放在 block0 的 0x1000，tb 逐字核对；
 *       写 0x0FFC = 0xC0DE 表示跑完。
 *
 *   +0x00  loaduh  期望 0x00001234
 *   +0x04  storeh  期望 0x0000ABCD（写进去再读回来）
 *   +0x08  sar -32>>3   期望 0xFFFFFFFC
 *   +0x0C  sar -32>>1   期望 0xFFFFFFF0
 *   +0x10  sar -32>>31  期望 0xFFFFFFFF
 *   +0x14  sar -32>>0   期望 0xFFFFFFE0（n=0 的边界）
 *   +0x18  100>>3       期望 0x0000000C
 *   +0x1C  (-32>>4) 存进 16 位再读回  期望 0x0000FFFE
 *   +0x20  loadsh 全局 -2            期望 0xFFFFFFFE
 *   +0x24  loadsh 全局 -32768        期望 0xFFFF8000（符号扩展边界）
 *   +0x28  loadsh 全局  32767        期望 0x00007FFF（正数不能补 1）
 *   +0x2C  storeh 负数后 loadsh      期望 0xFFFFFFE0
 *   +0x30  loadsh 栈槽局部 -3        期望 0xFFFFFFFD
 *   +0x34  loadsh 寄存器地址（指针）  期望 0xFFFFFFE0
 *   +0x38  extsh：int 0x8000 -> short -> int  期望 0xFFFF8000
 *   +0x3C  负 short 参与算术（>>1）   期望 0xFFFFFFF0
 *   +0x40  storeh 全局后 data 仍被使用 期望 0xFFFFFFF9（-7）
 *   +0x44  loadsb 全局 -1            期望 0xFFFFFFFF（lb 零扩展，后端补符号）
 *   +0x48  loadsb 全局 -128          期望 0xFFFFFF80
 *   +0x4C  loadsb 寄存器地址（指针）  期望 0xFFFFFF80
 *   +0x50  storeb 负数后 loadsb      期望 0xFFFFFFFE（-2）
 *   +0x54  extsb(0x80)               期望 0xFFFFFF80
 *   +0x58  plain char 0xA5（无符号） 期望 0x000000A5
 *   +0x5C  变量移位量 sar（-32 >> sh，sh=3） 期望 0xFFFFFFFC（R 型 sra）
 *
 * 注意
 * ----
 *   * `neg` 必须是 volatile：否则 cproc/QBE 会在编译期把 `neg >> 3` 折成常量，
 *     测的就不是后端合成了。
 *   * 全程不用乘除法（默认构建把乘除单元裁掉了）；0x1000+4*i 的地址由
 *     常量表达式在编译期算好，不生成乘法。
 *   * 用 `void main`：crt0 是 `jal zero, zero, @main`，不接返回值。
 *===========================================================================*/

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
