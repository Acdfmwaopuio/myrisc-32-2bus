	// 条件分支测试 — bneq, bgt, blt, bge, ble
	// 每条测试两次

	.org 0x00
start:
	addi r1, r0, 5
	addi r2, r0, 5
	addi r3, r0, 3
	addi r4, r0, 7

	// ── bneq: rs1 != rs2 时跳 ──
	// test1: 5 != 3 → 跳
	//0x10
	bneq r1, r3, @neq_ok1
	addi r0, r0, 0             // 不应执行
neq_ok1:
	// test2: 5 != 5 → 不跳
	bneq r1, r2, @neq_fail
	nop                         // 此处应执行
	//0x20
	addi r5, r0, 1              // r5 = 1 标记

	// ── bgt: rs1 > rs2 时跳 ──
	// test1: 7 > 3 → 跳
	bgt r4, r3, @bgt_ok1
	addi r0, r0, 0             // 不应执行
bgt_ok1:
	// test2: 3 > 7 → 不跳
	bgt r3, r4, @bgt_fail
	//0x30
	nop                         // 此处应执行
	addi r6, r0, 1              // r6 = 1 标记

	// ── blt: rs1 < rs2 时跳 ──
	// test1: 3 < 7 → 跳
	blt r3, r4, @blt_ok1
	addi r0, r0, 0             // 不应执行
blt_ok1:
	// test2: 7 < 3 → 不跳
	//0x40
	blt r4, r3, @blt_fail
	nop                         // 此处应执行
	addi r7, r0, 1              // r7 = 1 标记

	// ── bge: rs1 >= rs2 时跳 ──
	// test1: 5 >= 5 → 跳
	bge r1, r2, @bge_ok1
	//0x50
	addi r0, r0, 0             // 不应执行
bge_ok1:
	// test2: 3 >= 5 → 不跳
	bge r3, r1, @bge_fail
	nop                         // 此处应执行
	addi r8, r0, 1              // r8 = 1 标记
	//0x60
	// ── ble: rs1 <= rs2 时跳 ──
	// test1: 3 <= 5 → 跳
	ble r3, r1, @ble_ok1
	addi r0, r0, 0             // 不应执行
ble_ok1:
	// test2: 7 <= 5 → 不跳
	ble r4, r1, @ble_fail
	nop                         // 此处应执行
	//0x70
	addi r9, r0, 1              // r9 = 1 标记

	// ── 全部通过后停在这里 ──
halt:
	beq r0, r0, @halt

	// 失败标签（实际不会执行到，但避免链接错误）
neq_fail:
bgt_fail:
blt_fail:
bge_fail:
ble_fail:
	beq r0, r0, @halt
