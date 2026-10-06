//=============================================================================
// link2_asm.s -- 【跨目标文件链接】测试的**汇编半边**（配合 link2_c.c）
//
//   bash test-instr/autotest/run_link2.sh        <- 用这个
//
// 这个文件**单独**汇编成 link2_asm.mo，和 C 编出来的 link2_c.mo 由 ld 链在
// 一起。它要证明两件事：
//
//   1. 汇编定义的符号，只要手写 `.globl`，C 侧就调得到（asm_helper）。
//   2. C 定义的函数，**不手写任何东西**也调得到（c_callback）—— 这靠的是
//      qbe 后端补发 `.globl`（本次修复）。回退那个修复，这里立刻报
//      `错误：link2_asm.mo:N 未定义符号 'c_callback'`。
//
// 操作数写法：本仓库汇编器两种风格都收，**顺序不一样**（parser.c:517-610）：
//     RISC-V 风格（推荐，本文件用）： lw rd, imm(rs1) / sw rs2, imm(rs1)
//     传统风格（qbe 生成的那种）：   lw rd, rs1, imm / sw rs1, rs2, imm
//   注意 store 那两行：括号形式是"数据在前"，三操作数形式是"**基址**在前"。
//
// 寄存器用 ABI 别名（parser.c 的 parse_reg 走 abi_reg_lookup）：
//     a0 = r4（第 1 个参数 / 返回值）   ra = r1   sp = r2
//=============================================================================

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
