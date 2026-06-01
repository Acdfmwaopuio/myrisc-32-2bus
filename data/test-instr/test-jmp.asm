	// 跳转指令测试 — jal
	// jal rd, simm16：rd = PC+4, PC += simm16

	.org 0x00
start:
	addi r1, r0, 0x0000          // r1 = 0

	// ── jal 向前跳 ──
	jal zero, r1, @target             // r1 = 此处PC+4, 跳转到target

	.org 0x10
target:
	
	lui r3, back		          // r2 = r1（搬运返回地址到r2用于观察）
	addi r3, zero, back
	// ── jal 向后跳回 ──
	jalr r3, r3, 0               // r3 = PC+4, 跳转回back
	nop
	.org 0x20
back:
	addi r4, r3, 0x0000          // r4 = r3（搬运返回地址到r4）
halt:
	beq r0, r0, 0x10
	
	.org 0x34
	beq r0, r3, 0x0
	//最终应该会卡在0x38

	// 预期：r1 = target 的 PC 值, r2 = r1, r3 = back 的 PC 值, r4 = r3
