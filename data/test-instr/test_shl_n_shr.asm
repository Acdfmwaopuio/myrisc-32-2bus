	.org 0x00
main:
	// ====== 准备数据 ======
	addi t0, zero, 0x01      // t0 = 1
	addi t1, zero, 0x02      // t1 = 2

	// ====== shl（R-type 统一移位）= shl rd, rs1, rs2
	// rs2[5]=0 → 左移, rs2[5]=1 → 右移
	// 移位数 = rs2[4:0]

	// shl: 左移 1 位   t0=1, t1=2  →  1 << 2 = 4
	shl a0, t0, t1
	addi zero, a0, 0

	// shl: 右移(rs2[5]=1)  需要 rs2 的 bit5=1
	// t0=1, rs2=0x21=33 (bit5=1, 移1位) →  1 >> 1 = 0
	addi s2, zero, 0x21      // s2 = 33 (bit5=1, 移1位)
	shl a1, t0, s2
	addi zero, a1, 0

	// shl: 左移 3 位 (rs2[5]=0)
	// t1=2, rs2=3 → 2 << 3 = 16
	addi t2, zero, 0x03
	shl a2, t1, t2
	addi zero, a2, 0

	// shl: 右移(rs2[5]=1)  t1=2, rs2=0x23=35 → 2 >> 3 = 0
	addi s1, zero, 0x23      // s1 = 35 (bit5=1, 移3位)
	shl a3, t1, s1
	addi zero, a3, 0

	// ====== shli（I-type 统一移位立即数）= shli rd, rs1, imm
	// imm[5]=0 → 左移, imm[5]=1 → 右移
	// 移位数 = imm[4:0]

	// shli: 左移 1 位   t0=1 → 1 << 1 = 2
	shli a1, t0, 0x01
	addi zero, a1, 0

	// shli: 左移 4 位   0x01 << 4 = 0x10 = 16
	shli a2, t0, 0x04
	addi zero, a2, 0

	// ====== rol（R-type 循环左移）= rol rd, rs1, rs2
	// rs2[5]=0 → 循环左移, rs2[5]=1 → 循环右移

	// rol: 左循环 1 位   t0=1, t1=2 → rotl(1, 2) = 0x00000004
	rol a3, t0, t1
	addi zero, a3, 0

	// rol: 右循环(rs2[5]=1)  t0=1, rs2=0x21=33 → rotr(1, 1) = 0x80000000
	rol a3, t0, s2
	addi zero, a3, 0

	// ====== roli（I-type 循环左移立即数）
	// 0x01 循环左移 1 位 → 0x02
	roli a1, t0, 0x01
	addi zero, a1, 0

	// 0x01 循环左移 4 位 → 0x10
	roli a2, t0, 0x04
	addi zero, a2, 0

halt:
	beq zero, zero, @halt
