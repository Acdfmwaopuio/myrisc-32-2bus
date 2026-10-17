/* board-tests/board_memmap.c -- 板上验证内存加深后的 4 个 8K 窗口
 *
 * 结果块在 block0 末尾 0x3E00（sp=0x4000 从上面往下用，栈很浅，够不着这里）。
 * 判据：把 data1..data4 每台**整 2048 字**填成 (tag<<24)|i，再逐字读回比较：
 *   - 若某台仍是 1024 深（地址高位被忽略），i 与 i+1024 会互相覆盖 -> 读回不符；
 *   - 若四台互相别名（译码错），后填的会盖掉先填的 -> 读回不符；
 *   - 值里带 tag，任何跨台混叠都必错。
 * data3/data4 的地址 0x8000/0xA000 在 C 里要用 lui 物化，顺带验证"基址寄存器访问"这条路。
 */
#define RES ((volatile unsigned int *)0x3E00u)

static unsigned total, fails, first_chk;

static void fill(volatile unsigned int *p, unsigned tag)
{
	unsigned int i;
	for (i = 0u; i < 2048u; i = i + 1u)
		p[i] = (tag << 24) | i;
}

static void verify(volatile unsigned int *p, unsigned tag)
{
	unsigned int i, got, want;
	unsigned int region = tag;

	for (i = 0u; i < 2048u; i = i + 1u) {
		got = p[i];
		want = (tag << 24) | i;
		total = total + 1u;
		if (got != want) {
			fails = fails + 1u;
			RES[5u + region] = RES[5u + region] + 1u;
			if (first_chk == 0u) {
				first_chk = total;
				RES[2] = total;
				RES[3] = got;
				RES[4] = want;
			}
		}
	}
}

int main(void)
{
	unsigned int i;

	for (i = 0u; i < 9u; i = i + 1u)	/* 0/1 保留给标记和失败数，2..8 是首错+分台计数 */
		RES[i] = 0u;
	RES[0] = 0x5A5A0001u;		/* 已开始 */

	total = 0u;
	fails = 0u;
	first_chk = 0u;

	fill((volatile unsigned int *)0x4000u, 0u);	/* data1 */
	fill((volatile unsigned int *)0x6000u, 1u);	/* data2 */
	fill((volatile unsigned int *)0x8000u, 2u);	/* data3（lui 0x8） */
	fill((volatile unsigned int *)0xA000u, 3u);	/* data4（lui 0xA） */

	verify((volatile unsigned int *)0x4000u, 0u);
	verify((volatile unsigned int *)0x6000u, 1u);
	verify((volatile unsigned int *)0x8000u, 2u);
	verify((volatile unsigned int *)0xA000u, 3u);

	/* 样本：首字 / 4K 交界（字 1024）/ 末字（2047） */
	RES[9]  = ((volatile unsigned int *)0x4000u)[0];
	RES[10] = ((volatile unsigned int *)0x6000u)[0];
	RES[11] = ((volatile unsigned int *)0x8000u)[0];
	RES[12] = ((volatile unsigned int *)0xA000u)[0];
	RES[13] = ((volatile unsigned int *)0x4000u)[1024];
	RES[14] = ((volatile unsigned int *)0x6000u)[1024];
	RES[15] = ((volatile unsigned int *)0x8000u)[1024];
	RES[16] = ((volatile unsigned int *)0xA000u)[1024];
	RES[17] = ((volatile unsigned int *)0x4000u)[2047];
	RES[18] = ((volatile unsigned int *)0x6000u)[2047];
	RES[19] = ((volatile unsigned int *)0x8000u)[2047];
	RES[20] = ((volatile unsigned int *)0xA000u)[2047];

	RES[1]  = fails;
	RES[21] = total;			/* 参与校验的字数 = 8192 */
	RES[0]  = 0xA5A50000u;			/* 最后写：跑完的证据 */

	for (;;)
		;
	return 0;
}
