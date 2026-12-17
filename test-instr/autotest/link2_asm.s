
	.text
	.align 4

// 被 C 调用 -> 必须 .globl，否则链接器在 C 那个 .o 里看不见它
	.globl asm_helper
asm_helper:
	addi	sp, sp, -8		// 开 8 字节帧（下面那条 jal 会覆盖 ra）
	sw	ra, 4(sp)		// 存返回地址

	addi	a0, a0, 1		// 把 x+1 传下去
	jal	ra, r0, @c_callback	// ★ 汇编 -> C：跨 .mo 的调用（本次修复点）
	addi	a0, a0, 0x1000		// 给返回值打个标记，好和 c_callback 的返回值区分

	lw	ra, 4(sp)
	addi	sp, sp, 8
	jalr	r0, ra, 0		// 返回（qbe 生成的就是这一条）
