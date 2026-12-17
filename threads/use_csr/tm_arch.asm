
	.text

	.globl tm_sch_entry
tm_sch_entry:
	swctx	r0			// → 内核组（组 0）；线程的寄存器一个都没动

	call tm_sch_sw	// C：存 pc、清定时器、轮转、写回 iret_addr，返回 a0 = 新组号

	.globl tm_sch_exit
tm_sch_exit:
	swctx	a0			// → 下一个线程的组
	iret				// 跳到 INTR_IRET_ADDR，清 isr_running，恢复中断使能
	
	.globl tm_th_init
tm_th_init:	// 线程初始化，每个线程仅调用一次
	la	a0, cur_tid	// 从cur_tid加载当前tid而不是愚蠢地耦合ctx编号
	lw 	a0, 0(a0) 	// a0 = 当前tid
	la	t0, tcbs	// t0 = &tcbs[0]
	shli	a0, a0, 4	// sizeof(ctx) == 16（见 tm.h 的ctx定义）
	add	a0, t0, a0	// 合成指向当前tcb的指针 ctx *tp
	lw	sp, 4(a0)	// sp = tcbs[tid].sp_init
	call	tm_th_init_c	// 初始化代码的c部分
	jr	a0		// 跳转到线程入口
