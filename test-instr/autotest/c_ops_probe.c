/*=============================================================================
 * c_ops_probe.c -- 后端新增操作的**语义自检**（不是"能编过"就算）
 *
 * 被测的三样东西（都是 2026-10 为跑 uC/OS-II/III 补的）：
 *   1. `unsigned short` 读：QBE 的 loaduh（ISA 没有 lh，后端用两条 lb 拼）
 *   2. `unsigned short` 写：QBE 的 storeh（ISA 没有 sh，后端用两条 sb 拆）
 *   3. 有符号整数 `>>` 常数：QBE 的 sar（ISA 只有逻辑右移，后端补符号位）
 *
 * 为什么必须有这个测试
 * --------------------
 *   这三处都是"**能编过**但**可能算错**"的典型：16 位访问如果符号扩展没处理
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

static unsigned short g_u16 = 0x1234u;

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

	*((volatile unsigned int *)0x0FFC) = 0xC0DEu;

	for (;;) {
	}
}
