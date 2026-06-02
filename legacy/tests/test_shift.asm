	.org 0x00
main:
	// 测试 shli（I-type 左移，真实指令）
	addi t0, zero, 0x01
	shli a0, t0, 0x01     // a0 = 1 << 1 = 2
	addi zero, a0, 0

	// 测试 shri（伪指令 → shli, simm[5]=1 右移）
	shri a1, a0, 0x01     // a1 = 2 >> 1 = 1
	addi zero, a1, 0

	// 测试 subi（I-type 减法立即数）
	subi a2, zero, 0x01   // a2 = 0 - 1 = -1
	addi zero, a2, 0

	// 测试 sub（R-type 减法）
	sub a3, a0, a2        // a3 = 2 - (-1) = 3
	addi zero, a3, 0

halt:
	beq zero, zero, @halt
