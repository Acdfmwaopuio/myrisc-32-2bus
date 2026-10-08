	.globl tm_sch_start
tm_sch_start: //开机开始线程调度的入口
	mv sp, a0 //因为是初始化，所以移动a0（tcbs[0]）到sp
	//把第0个清空的现场加载到寄存器,并执行th0
	//对应的pc已经在之前加载到了iret
	jal zero, zero, @tm_sch_restore 

	// 定时器中断服务函数的入口
	.globl tm_sch_entry
tm_sch_entry:
	addi	sp, sp, -64
	sw	ra,   4(sp)
	sw	sp,   8(sp) //仅仅保存，但是没必要使用
	sw	gp,  12(sp)
	sw	tp,  16(sp)
	sw	a0,  20(sp)
	sw	a1,  24(sp)
	sw	a2,  28(sp)
	sw	a3,  32(sp)
	sw	s0,  36(sp)
	sw	s1, 40(sp)
	sw	s2, 44(sp)
	sw	s3, 48(sp)
	sw	t0, 52(sp)
	sw	t1, 56(sp)
	sw	t2, 60(sp)
tm_call_sch_sw:
	//这里把sp作为传入参数,调度下一个线程，
	//并把sp作为返回值，得到下一个线程的sp
	mv	a0, sp
	jal	ra, r0, @tm_sch_sw
	mv	sp, a0
	
tm_sch_restore:
	lw	ra,   4(sp)
	//此处不恢复sp的原因是：sp涉及恢复过程，
	//应该在最后使用算术指令恢复才对
	lw	gp,  12(sp)
	lw	tp,  16(sp)
	lw	a0,  20(sp)
	lw	a1,  24(sp)
	lw	a2,  28(sp)
	lw	a3,  32(sp)
	lw	s0,  36(sp)
	lw	s1, 40(sp)
	lw	s2, 44(sp)
	lw	s3, 48(sp)
	lw	t0, 52(sp)
	lw	t1, 56(sp)
	lw	t2, 60(sp)
	addi	sp, sp, 64		
	iret
