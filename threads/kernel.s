
	.text

	.globl delay_loops
delay_loops:
dl_loop:
	addi	a0, a0, -1
	beqz	a0, dl_done		// = beq a0, r0, @dl_done（往前出循环，条件分支）
	j	dl_loop		// 无条件回边：PC 这一拍就定死，中断抢不走
dl_done:
	ret			// 返回 ra（r1）—— 本文件里唯一的函数返回

	.globl sched_start
sched_start:
	add	sp, a0, r0		// sp = framep
	j	restore_tail	// 不要返回地址：下面以 iret 收尾

	.globl sched_entry
sched_entry:
	addi	sp, sp, -64
	sw	r1,   4(sp)
	sw	r2,   8(sp)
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

	add	a0, sp, r0
	call	sched_switch
	add	sp, a0, r0		// sp = 下一个线程的 framep

restore_tail:
//   顺序要紧：r1/r3..r15 先读，**sp(r2) 不读** —— 最后那条 addi 直接把它算出来，
//   免得"用 sp 当基址"和"往 sp 里装值"打架。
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
	addi	sp, sp, 64		// ★ 这一条**就是** sp 的恢复
	iret				// 跳到 iret_addr + 清 isr_running（重新开中断）
