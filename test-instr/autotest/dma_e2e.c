/*=============================================================================
 * dma_e2e.c -- 端到端（C 版）：CPU 程序真的去使用 DMA
 *
 * 与 dma_e2e.asm 是同一件事的两份实现，**结果字布局完全一致**，所以共用
 * 同一个 tb（dma_e2e_tb.v）。这样跑一遍就同时验了两件事：
 *   1. DMA 能被程序用起来；
 *   2. C 工具链（cproc → qbe → 汇编器）在新内存图下仍然能用。
 *
 * 编译链条（见 run_dma_c.sh）：
 *   cproc -emit-qbe  →  qbe  →  汇编器  →  字级 hex  →  iverilog/vvp
 *
 * 几点值得记下的（都是这次踩出来的）
 * ---------------------------------
 *   * **栈顶**：crt0 的 `lui sp, <x>` 由 qbe 的 myrisc32 后端
 *     （tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c）硬编码。新内存图下 RAM 只有
 *     低 32K，所以那里必须是 `lui sp, 0x4`（sp = 0x4000 = block0 顶端）。
 *     源码改了**必须重编 qbe**，否则栈落在 0x10000 的空洞里 —— 现象是"能跑但
 *     一用栈就错"，极难查。
 *   * **不要用数组下标**：`a[i]` 对 `int*` 要乘 4，而乘除单元在 alu.v:62 被
 *     `ifdef USE_MULDIV` 整块裁掉（默认关闭）。本文件全部用指针自增，生成的
 *     代码里不需要乘法。
 *   * **32 位常量**：`li` 只有 16 位立即数，所以 `0xA5A50000` 这种要走
 *     lui+addi —— 后端 loadcon 会自己拆，但 `0xFFFF_FC00` 直接写成负数常量
 *     （`-0x400`）最省事。
 *
 * 结果字（写在 block0 的 0x1000 起，8 个，与 .asm 版逐项对应）
 * -----------------------------------------------------------
 *   +0x00 违规后的 STAT      期望 err=1、done=0、busy=0
 *   +0x04 PERR               期望 valid=1、dev=1、is_dma=1、is_cpu=0
 *   +0x08 违规后的 data4[0]  期望 0
 *   +0x0C 正常搬运后的 STAT  期望 done=1、busy=0、err=0
 *   +0x10 等待期间的轮询圈数 期望 > 3（判据 B）
 *   +0x14 比对失败字数       期望 0
 *   +0x18 data4[0]           期望 0xA5A50000
 *   +0x1C data4[63]          期望 0xA5A5003F
 *
 * 完成标志：C 里改不了 r15，所以往 0x0FFC 写一个 done magic（0xC0DE）；
 *           tb 接受"r15=0xAA"或"done magic"任意一种。
 *===========================================================================*/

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
#define DST_ADDR  ((volatile unsigned int *)0x7000)
#define RES_ADDR  ((volatile unsigned int *)0x1000)
#define DONE_ADDR ((volatile unsigned int *)0x0FFC)
#define DONE_MAGIC 0xC0DE

void main(void)
{
	volatile unsigned int *res = RES_ADDR;
	volatile unsigned int *s, *d;
	unsigned int i, spins, nbad;

	*DONE_ADDR = 0;

	/* (1) CPU 填源 data1、清目标 data4（此刻两块都还归 CPU） */
	s = SRC_ADDR;
	d = DST_ADDR;
	for (i = 0; i < NCPY; i = i + 1) {
		*s = 0xA5A50000u + i;		/* 每个字都不同，搬错一眼能看出来 */
		s = s + 1;
		*d = 0;
		d = d + 1;
	}

	/* (2) 配置：data1 -> data4，64 次，宽 4 字节，步长 +4 */
	DMA_BASE[R_SRC]  = 0x4000u;
	DMA_BASE[R_DST]  = 0x7000u;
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
	s = SRC_ADDR;
	d = DST_ADDR;
	for (i = 0; i < NCPY; i = i + 1) {
		if (*s != *d)
			nbad = nbad + 1;
		s = s + 1;
		d = d + 1;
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
