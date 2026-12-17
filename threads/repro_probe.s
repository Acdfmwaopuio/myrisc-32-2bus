
	.text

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

// 装魔数：计数器 r3，魔数 r4..r15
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

// 空转（中断就插在这里）
rp_spin:
	addi	r3, r3, -1
	bnez	r3, rp_spin		// = bneq r3, r0, @rp_spin（条件分支直接回边）

// 抄快照：r1(ra) 已经存在栈里了，这里借它当基址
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

// 装回 + 返回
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
