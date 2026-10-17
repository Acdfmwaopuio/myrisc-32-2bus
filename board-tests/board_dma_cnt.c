/* board-tests/board_dma_cnt.c -- 板上验证 dma_ctrl 的 +0x1C CNT（已完成传输次数）
 *
 * 自包含：不 include 任何东西、不往用户串口打（判定只认结果块）。
 * 结果块 0x9F00 起 24 个字，DM 停机后用 rd32 读回。
 *
 * 源/目标用 data1(0x4000) / data2(0x6000)：这两台的 own 位可写，才能交给 DMA
 * （block0 的 own 是硬连 0，DMA 永远不能碰）。
 * 结果块放 data3(0x9F00)：T3 采样期间 data1/data2 都归 DMA，CPU 只有 data3 能写。
 */
#define RES      ((volatile unsigned int *)0x9F00u)

#define D_SRC    (*(volatile unsigned int *)0xFFFFFC00u)
#define D_DST    (*(volatile unsigned int *)0xFFFFFC04u)
#define D_LEN    (*(volatile unsigned int *)0xFFFFFC08u)
#define D_CTL    (*(volatile unsigned int *)0xFFFFFC0Cu)
#define D_STAT   (*(volatile unsigned int *)0xFFFFFC10u)
#define D_SINC   (*(volatile unsigned int *)0xFFFFFC14u)
#define D_DINC   (*(volatile unsigned int *)0xFFFFFC18u)
#define D_CNT    (*(volatile unsigned int *)0xFFFFFC1Cu)
#define B_OWN    (*(volatile unsigned int *)0xFFFFFC20u)
#define B_PERR   (*(volatile unsigned int *)0xFFFFFC24u)

#define TMR_CTRL  (*(volatile unsigned int *)(-0x1400))
#define TMR_LOAD  (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT (*(volatile unsigned int *)(-0x13F8))

#define SRCW  ((volatile unsigned int *)0x4000u)	/* data1 */
#define DSTW  ((volatile unsigned int *)0x6000u)	/* data2 */

#define ST_BUSY 1u
#define ST_DONE 2u
#define ST_ERR  4u

#define N200 1000u

static unsigned int fails, chk_idx, have_first, f_idx, f_got, f_want;

static void chk(unsigned int got, unsigned int want)
{
	chk_idx = chk_idx + 1u;
	if (got != want) {
		fails = fails + 1u;
		if (have_first == 0u) {
			have_first = 1u;
			f_idx = chk_idx;
			f_got = got;
			f_want = want;
		}
	}
}

/* 启动一笔：4 字节宽、IRQ 关、先清 done/err */
static void kick(void)
{
	D_STAT = 6u;
	D_CTL  = 0x11u;			/* width=2(4B) << 3 | en */
}

int main(void)
{
	unsigned int i;
	unsigned int cnt_abort, final_cnt, derr, t5b, t5a, perr0;

	RES[0] = 0x5A5A0001u;		/* "已开始" */

	TMR_LOAD = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL = 1u;

	B_PERR = 0x8000u;		/* W1C：清掉旧违规记录 */
	perr0 = B_PERR;

	/* 保险：DMA 必须停着、所有权全 CPU */
	D_CTL = 0u;
	B_OWN = 0u;
	i = 0u;
	while ((D_STAT & ST_BUSY) && (i < 100000u)) i = i + 1u;
	D_STAT = 6u;

	/* ---- T1: LEN=8 完整搬完 -> CNT 应为 7（末笔不自增）----
	 * 先跑这一笔还有个副作用：启动时会把 cur_cnt 清零，把上一轮遗留的进度洗掉。 */
	for (i = 0u; i < 8u; i = i + 1u) {
		SRCW[i] = 0xA0000000u + i;
		DSTW[i] = 0xDEADBEEFu;
	}
	B_OWN = 6u;			/* data1 + data2 归 DMA */
	D_SRC = 0x4000u;
	D_DST = 0x6000u;
	D_LEN = 8u;
	D_SINC = 4u;
	D_DINC = 4u;
	kick();
	i = 0u;
	while ((D_STAT & ST_BUSY) && (i < 100000u)) i = i + 1u;
	RES[5] = D_CNT;
	B_OWN = 0u;
	for (i = 0u; i < 8u; i = i + 1u) chk(DSTW[i], 0xA0000000u + i);

	/* ---- T2: LEN=0 空搬运 —— 观察 CNT 是否被清零 ----
	 * RTL 里 r_len==0 的分支只置 done，**没有**清 cur_cnt（dma_ctrl.v:255-258），
	 * 所以这里期望读回上一步的 7。这是当前实现的边界，只记录不判错。 */
	D_LEN = 0u;
	kick();
	i = 0u;
	while (!(D_STAT & ST_DONE) && (i < 100000u)) i = i + 1u;
	RES[6] = D_CNT;
	D_STAT = 6u;
	D_CTL = 0u;

	/* ---- T3: 1000 字长搬 + 运行期采样 8 次 + 中止 ---- */
	for (i = 0u; i < N200; i = i + 1u) {
		SRCW[i] = 0xC0000000u + i;
		DSTW[i] = 0xBAD00000u + i;
	}
	B_OWN = 6u;
	D_SRC = 0x4000u;
	D_DST = 0x6000u;
	D_LEN = N200;
	D_SINC = 4u;
	D_DINC = 4u;
	kick();
	i = 0u;
	while (!(D_STAT & ST_BUSY) && (i < 100000u)) i = i + 1u;
	/* 每轮只读一次 CNT、写一次内存 —— 循环体足够便宜，才采得到"中途"的值 */
	for (i = 0u; i < 8u; i = i + 1u) RES[7 + i] = D_CNT;
	D_CTL = 0u;			/* 中止 */
	i = 0u;
	while ((D_STAT & ST_BUSY) && (i < 100000u)) i = i + 1u;
	cnt_abort = D_CNT;
	RES[15] = cnt_abort;

	/* ---- T4: 从 cnt_abort 续跑，校验全部 1000 字 ---- */
	if (cnt_abort > N200) cnt_abort = 0u;
	D_SRC = 0x4000u + (cnt_abort << 2);
	D_DST = 0x6000u + (cnt_abort << 2);
	D_LEN = N200 - cnt_abort;
	D_SINC = 4u;
	D_DINC = 4u;
	kick();
	i = 0u;
	while ((D_STAT & ST_BUSY) && (i < 100000u)) i = i + 1u;
	RES[16] = D_CNT;
	B_OWN = 0u;
	derr = 0u;
	for (i = 0u; i < N200; i = i + 1u)
		if (DSTW[i] != (0xC0000000u + i)) derr = derr + 1u;
	RES[17] = derr;
	chk(derr, 0u);

	/* ---- T5: 写 +0x1C 必须被忽略 ---- */
	t5b = D_CNT;
	D_CNT = 0x12345678u;
	t5a = D_CNT;
	RES[18] = t5b;
	RES[19] = t5a;
	chk(t5a, t5b);

	/* ---- 收尾 ---- */
	D_CTL = 0u;
	B_OWN = 0u;
	RES[20] = perr0;
	RES[21] = B_PERR;
	RES[22] = 0xFFFFFFFFu - TMR_COUNT;	/* 已跑拍数 */
	RES[23] = D_STAT;

	RES[1] = fails;
	RES[2] = f_idx;
	RES[3] = f_got;
	RES[4] = f_want;
	RES[0] = 0xA5A50000u;		/* 最后写：这才是"跑完"的证据 */

	for (;;) {
		/* 停在原地等 DM 读结果块；不要返回 */
	}
	return 0;
}
