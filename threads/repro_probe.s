//=============================================================================
// threads/repro_probe.s —— repro.c 用的三个汇编原语
//
// 为什么不写成 C
// --------------
//   这三个函数的**全部意义**就在于精确控制"哪个值放在哪个寄存器里"：
//     * reg_probe  要把 12 个不同魔数摊在 r4..r15 上，再原样抄回来 ——
//      C 没有"指定寄存器"的语法，写出来编译器会把它们全放栈上，那就变成
//      测内存不是测寄存器了。
//     * mem_probe  反过来：计数器**必须**在内存里，而且要复刻 C 版
//      `volatile unsigned k; while (k--)` 的三条指令（lw / 减一 / sw）。
//     * isr_trivial 是"什么都不做的 ISR"：清两个中断源、记一个数就 iret。
//      用它把"中断进出的开销"和"换线程的开销"分开 —— 这是本复现最关键的
//      一次对照。
//
// ⚠ 本仓库的 C ABI 寄存器号（**唯一真相**：tools/assembler/src/abi_regs.h）
// ----------------------------------------------------------------------
//     zero=0  ra=1  sp=2  gp=3  tp/t3=4
//     a0=5    a1=6  a2=7  a3=8
//     s0=9    s1=10 s2=11 s3=12
//     t0=13   t1=14 t2=15
//   **参数在 a0=r5 / a1=r6，不在 r10/r11** —— 写错的话 `mv r3, r10` 取到的是
//   s1（调用者的一个活跃变量），循环圈数就变成随机值；`snap` 指针也会取成
//   垃圾地址，快照全写飞。本文件第一版就是踩了这个坑（现象：C1 行 bad=fff
//   且 12 个值全 0，因为 g_snap 压根没被写过）。
//
// 帧偏移（reg_probe）
// ------------------
//     4(sp)  ra        —— 唯一的返回地址，最后装回
//    12(sp)  r3        —— 计数器（转完应该是 0）
//    16..60  r4..r15   —— 12 个魔数 0x1004..0x100F
//    64(sp)  snap 指针 —— 转完之后用它当基址把 r3..r15 抄出去
//   帧共 80 字节。
//
//   ⚠ 抄快照的时候**故意不关中断**：要测的就是"中断回来之后寄存器还在不在"，
//     关掉中断就把要测的东西屏蔽掉了。
//   ⚠ ABI：入口把 r1、r3..r15 全存进自己的帧、出口全装回，所以不管 cproc
//     把哪些寄存器当 callee-saved，本函数都是干净的。
//
// 操作数写法：RISC-V 风格（数据在前）——`sw rs2, imm(rs1)`，与 kernel.s 一致。
//=============================================================================

	.text

//-----------------------------------------------------------------------------
// void reg_probe(unsigned iters, unsigned *snap)
//   转 iters 圈（计数器在 r3，魔数在 r4..r15），然后把 r3..r15 抄进 snap[0..12]。
//-----------------------------------------------------------------------------
	.globl reg_probe
reg_probe:
	addi	sp, sp, -80
	sw	r1,   4(sp)
	sw	r3,  12(sp)
	sw	r4,  16(sp)
	sw	r5,  20(sp)
	sw	r6,  24(sp)
	sw	r7,  28(sp)
	sw	r8,  32(sp)
	sw	r9,  36(sp)
	sw	r10, 40(sp)
	sw	r11, 44(sp)
	sw	r12, 48(sp)
	sw	r13, 52(sp)
	sw	r14, 56(sp)
	sw	r15, 60(sp)
	sw	r6,  64(sp)		// snap 指针（a1 = r6）—— 下面 r6 要被魔数占用

// ---- 装魔数：计数器 r3，魔数 r4..r15 ----
	mv	r3, r5			// r3 = iters（a0 = r5）
	li	r4,  0x1004
	li	r5,  0x1005
	li	r6,  0x1006
	li	r7,  0x1007
	li	r8,  0x1008
	li	r9,  0x1009
	li	r10, 0x100A
	li	r11, 0x100B
	li	r12, 0x100C
	li	r13, 0x100D
	li	r14, 0x100E
	li	r15, 0x100F

// ---- 空转（中断就插在这里）----
rp_spin:
	addi	r3, r3, -1
	bnez	r3, rp_spin		// = bneq r3, r0, @rp_spin（条件分支直接回边）

// ---- 抄快照：r1(ra) 已经存在栈里了，这里借它当基址 ----
	lw	r1, 64(sp)		// r1 = snap
	sw	r3,   0(r1)
	sw	r4,   4(r1)
	sw	r5,   8(r1)
	sw	r6,  12(r1)
	sw	r7,  16(r1)
	sw	r8,  20(r1)
	sw	r9,  24(r1)
	sw	r10, 28(r1)
	sw	r11, 32(r1)
	sw	r12, 36(r1)
	sw	r13, 40(r1)
	sw	r14, 44(r1)
	sw	r15, 48(r1)

// ---- 装回 + 返回 ----
	lw	r1,   4(sp)
	lw	r3,  12(sp)
	lw	r4,  16(sp)
	lw	r5,  20(sp)
	lw	r6,  24(sp)
	lw	r7,  28(sp)
	lw	r8,  32(sp)
	lw	r9,  36(sp)
	lw	r10, 40(sp)
	lw	r11, 44(sp)
	lw	r12, 48(sp)
	lw	r13, 52(sp)
	lw	r14, 56(sp)
	lw	r15, 60(sp)
	addi	sp, sp, 80
	ret

//-----------------------------------------------------------------------------
// void mem_probe(unsigned iters, volatile unsigned *cnt)
//   计数器放在**内存**里 —— 这就是 C 版 busy_wait 的形状：
//       lw / 减一 / sw / bne
//   a1(r6) 必须活过整个循环（它会被中断打断很多次）。
//-----------------------------------------------------------------------------
	.globl mem_probe
mem_probe:
	addi	sp, sp, -16
	sw	r1,  0(sp)
	sw	r13, 4(sp)
	sw	r5, 0(r6)		// *cnt = iters（a0 = r5）
mp_spin:
	lw	r13, 0(r6)
	addi	r13, r13, -1
	sw	r13, 0(r6)
	bnez	r13, mp_spin		// = bneq r13, r0, @mp_spin（条件分支直接回边）
	lw	r1,  0(sp)
	lw	r13, 4(sp)
	addi	sp, sp, 16
	ret

//-----------------------------------------------------------------------------
// void mem_probe_j(unsigned iters, volatile unsigned *cnt)
//   **和 mem_probe 唯一的差别：回边用"条件分支往前出 + 无条件跳转跳回"**，
//   而不是"条件分支直接往回跳"。
//
//   为什么要这一对：板上实测 `busy_wait` / `mem_probe` / `reg_probe` 会提前
//   出来，而 `count_loop`（qbe 恰好也编成"beq 出去 + jal 跳回"的形状）从不提前出来。
//   两者循环体一模一样，差别只在**收尾那条指令**。
//   这一对把变量收到最小：同一条循环、同一个计数器，只换回边指令。
//   （源码用伪指令写，编码就是下面这种；形状才是关键，助记符写法只是可读性）
//     mem_probe_c : lw / addi / sw / bnez r13, mp_spin
//                     └ 编码是 `bneq r13, r0, @mp_spin` —— **条件分支直接回边**
//     mem_probe_j : lw / addi / sw / beqz r13, mpj_done / j mpj_spin
//                     └ 编码是 `beq r13, r0` + `jal zero, r0` —— 回边**无条件**
//   如果 c 坏而 j 好，那问题就锁死在「被中断时，已成立的条件分支没能把 PC
//   稳定在新地址上」。
//-----------------------------------------------------------------------------
	.globl mem_probe_j
mem_probe_j:
	addi	sp, sp, -16
	sw	r1,  0(sp)
	sw	r13, 4(sp)
	sw	r5, 0(r6)		// *cnt = iters
mpj_spin:
	lw	r13, 0(r6)
	addi	r13, r13, -1
	sw	r13, 0(r6)
	beqz	r13, mpj_done		// = beq r13, r0, @mpj_done（往前出循环）
	j	mpj_spin		// 无条件回边（= jal zero, r0, @mpj_spin）
mpj_done:
	lw	r1,  0(sp)
	lw	r13, 4(sp)
	addi	sp, sp, 16
	ret

//-----------------------------------------------------------------------------
// void isr_trivial(void) —— 什么都不做的 ISR：清两个中断源、记一次数就 iret
//
//   它**不换线程**（不碰 tcb / cur / INTR_IRET_ADDR），也不 +g_tick。
//   拿它和 sched_entry 对照：
//     * 用 isr_trivial 时循环还是被提前打断 -> 问题在"中断进出"本身
//     * 换回 sched_entry 才打断              -> 问题在 kernel.s 的现场存取
//
//   "记一次数"是往 0x2000 那个**裸地址**上加一（.data 到 0x1128 为止，任务栈
//   从 0x2800 才起，中间这段是空的）。C 侧用 ISR_NOP_CNT 读它。
//   ⚠ 有这个数才能分清"循环真的被提前打断了"和"量出来的是假的"：
//     若 cyc 很小而 nop_cnt ≈ cyc/TICK_CYCLES，那就是真打断了。
//
//   只用 r5/r6/r13/r14，全部存/装回去 —— 否则这个"对照"自己就把被中断的
//   代码弄坏了，测出来的东西没有意义。
//   ⚠ 顺序不能反：先撤定时器的电平，再清 intr_ctrl 的粘滞挂起位。
//-----------------------------------------------------------------------------
	.globl isr_trivial
isr_trivial:
	addi	sp, sp, -16
	sw	r5,   0(sp)
	sw	r6,   4(sp)
	sw	r13,  8(sp)
	sw	r14, 12(sp)
	li	r5, -0x1400		// 0xFFFFEC00 定时器基址
	li	r6, 1
	sw	r6, 0x0C(r5)		// TIMER0_STATUS：写 1 清（撤掉 irq0 电平）
	li	r5, -0x1000		// 0xFFFFF000 intr_ctrl 基址
	sw	r6, 0x0C(r5)		// INTR_IRQS：写 1 清（粘滞挂起位）
	li	r13, 0x2000		// 中断次数计数器
	lw	r14, 0(r13)
	addi	r14, r14, 1
	sw	r14, 0(r13)
	lw	r5,   0(sp)
	lw	r6,   4(sp)
	lw	r13,  8(sp)
	lw	r14, 12(sp)
	addi	sp, sp, 16
	iret
