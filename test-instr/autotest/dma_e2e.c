
#define DMA_BASE  ((volatile unsigned int *)(-0x400))	/* 0xFFFF_FC00 */
#define BCTL_BASE ((volatile unsigned int *)(-0x3E0))	/* 0xFFFF_FC20 */

/* bus_ctrl_reg 的偏移（r9 已经是它的基址，别再往上加 0x20） */
#define R_OWN  0
#define R_PERR 1

/* dma_ctrl 的偏移 */
#define R_SRC  0
#define R_DST  1
#define R_LEN  2
#define R_CTL  3
#define R_STAT 4
#define R_SINC 5
#define R_DINC 6

#define NCPY 64

#define SRC_ADDR  ((volatile unsigned int *)0x4000)
#define DST_ADDR  ((volatile unsigned int *)0xA000)
#define RES_ADDR  ((volatile unsigned int *)0x1000)
#define DONE_ADDR ((volatile unsigned int *)0x0FFC)
#define DONE_MAGIC 0xC0DE

void main(void)
{
	volatile unsigned int *res = RES_ADDR;
	unsigned int i, spins, nbad;

	*DONE_ADDR = 0;

	/* (1) CPU 填源 data1、清目标 data4（此刻两块都还归 CPU）
	 *     这里刻意用**数组下标**：`src[i]`（int *）在 ISA 层面是"乘以 4"，
	 *     而乘除单元默认被裁掉。能跑起来就说明后端把 *4 削成了左移两位。 */
	for (i = 0; i < NCPY; i = i + 1) {
		SRC_ADDR[i] = 0xA5A50000u + i;	/* 每个字都不同，搬错一眼能看出来 */
		DST_ADDR[i] = 0;
	}

	/* (2) 配置：data1 -> data4，64 次，宽 4 字节，步长 +4 */
	DMA_BASE[R_SRC]  = 0x4000u;
	DMA_BASE[R_DST]  = 0xA000u;
	DMA_BASE[R_LEN]  = NCPY;
	DMA_BASE[R_SINC] = 4;
	DMA_BASE[R_DINC] = 4;

	/* (3) 【故意违规】OWN 全 0（全归 CPU）就启动 ——
	 *     DMA 第一笔是"读 data1"，会被北桥拒绝、中止，且一个字节都不写 */
	BCTL_BASE[R_OWN] = 0;
	DMA_BASE[R_CTL]  = 0x11;		/* en=1, width=4字节 */

	while (DMA_BASE[R_STAT] & 1u) {
		/* 等 busy 落（违规会立刻中止） */
	}
	*res = DMA_BASE[R_STAT];  res = res + 1;
	*res = BCTL_BASE[R_PERR]; res = res + 1;
	*res = DST_ADDR[0];       res = res + 1;

	DMA_BASE[R_STAT] = 4;			/* 清 err（W1C：写 bit2） */

	/* (4) 【正常】把 data1 与 data4 交给 DMA，再启动。
	 *     轮询 busy 的同时数圈数 —— 判据 B：等待期间 CPU 确实在跑 */
	BCTL_BASE[R_OWN] = 0x12;		/* own[1]=data1 | own[4]=data4 */
	DMA_BASE[R_CTL]  = 0x11;

	spins = 0;
	while (DMA_BASE[R_STAT] & 1u) {
		spins = spins + 1;
	}

	*res = DMA_BASE[R_STAT]; res = res + 1;
	*res = spins;            res = res + 1;

	/* (5) 收回所有权 —— **两块都要收**：比对要读 data1，只收 data4 的话
	 *     CPU 一读源就违规、拿回 0，于是"64 个字全不一致" */
	BCTL_BASE[R_OWN] = 0;

	nbad = 0;
	for (i = 0; i < NCPY; i = i + 1) {
		if (SRC_ADDR[i] != DST_ADDR[i])
			nbad = nbad + 1;
	}

	*res = nbad;              res = res + 1;
	*res = DST_ADDR[0];       res = res + 1;
	*res = DST_ADDR[NCPY - 1]; res = res + 1;

	/* (6) 完成标志 + 停住 */
	*DONE_ADDR = DONE_MAGIC;

	while (1) {
		/* 停在这里等 tb 判 */
	}
}
