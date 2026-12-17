
	.org 0x0000
start:
	li   r4, -0x400           // r4  = 0xFFFF_FC00  DMA 寄存器窗
	li   r9, -0x3E0           // r9  = 0xFFFF_FC20  总线控制寄存器
	li   r10, 0x1000          // r10 = 结果字写入指针

// ── 1) CPU 填源 data1（0x4000，64 字），清目标 data4（0xA000，64 字）─────
//      ⚠ 0xA000 > 0x7FFF，`li`（16 位立即数）装不下，要用 lui 装基址。
	li   r1, 0x4000
	lui  r2, 0xA5A50          // r2 = 0xA5A50000（li 只有 16 位，装不下）
	li   r3, 64
fill_src:
	sw   r2, 0(r1)
	addi r1, r1, 4
	addi r2, r2, 1
	addi r3, r3, -1
	bneq r3, r0, @fill_src

	lui  r1, 0xA               // r1 = 0x0000_A000（data4 基址）
	li   r3, 64
fill_dst:
	sw   r0, 0(r1)
	addi r1, r1, 4
	addi r3, r3, -1
	bneq r3, r0, @fill_dst

// ── 2) 配置 DMA：data1 -> data4，64 次，宽 4 字节，步长 +4 ───────────────
	li   r5, 0x4000
	sw   r5, 0x00(r4)         // SRC
	lui  r5, 0xA
	sw   r5, 0x04(r4)         // DST = 0xA000
	li   r5, 64
	sw   r5, 0x08(r4)         // LEN
	li   r5, 4
	sw   r5, 0x14(r4)         // SRC_INC = +4
	sw   r5, 0x18(r4)         // DST_INC = +4

// ── 3) 【故意违规】显式把 OWN 写成全 0，然后直接启动 ────────────────────
//      DMA 第一笔是"读 data1"，而 data1 归 CPU → h1 选中 CPU 的设备 = 违规
	sw   r0, 0x00(r9)         // OWN = 0（全归 CPU；复位值本来就是 0，显式写一遍）
	li   r5, 0x11             // CTL: en=1, width=4字节(2<<3)
	sw   r5, 0x0C(r4)         // 启动

	li   r7, 1                // busy 掩码
wait_a:
	lw   r6, 0x10(r4)         // STAT
	and  r8, r6, r7
	bneq r8, r0, @wait_a      // busy 还在就等（违规会立刻中止）
	sw   r6, 0(r10)           // [0x1000] = 违规后的 STAT
	addi r10, r10, 4

	lw   r6, 0x04(r9)         // PERR
	sw   r6, 0(r10)           // [0x1004]
	addi r10, r10, 4

	lui  r1, 0xA               // r1 = data4 基址
	lw   r6, 0(r1)            // data4[0]：违规中止，应仍是 0
	sw   r6, 0(r10)           // [0x1008]
	addi r10, r10, 4

	li   r5, 4                // 清 STAT.err（W1C：写 bit2）
	sw   r5, 0x10(r4)

// ── 4) 【正常】OWN 把 data1 与 data4 交给 DMA，再启动 ──────────────────
	li   r5, 0x12             // own[1]=data1(2) | own[4]=data4(16) = 0x12
	sw   r5, 0x00(r9)
	li   r5, 0x11
	sw   r5, 0x0C(r4)         // 启动

	li   r11, 0               // 轮询圈数（判据 B）
	li   r7, 1
wait_b:
	lw   r6, 0x10(r4)
	and  r8, r6, r7
	beq  r8, r0, @done_b      // busy 落了
	addi r11, r11, 1
	beq  r0, r0, @wait_b
done_b:
	sw   r6, 0(r10)           // [0x100C] = 正常搬运后的 STAT
	addi r10, r10, 4
	sw   r11, 0(r10)          // [0x1010] = 圈数
	addi r10, r10, 4

// ── 5) 收回 data4 的所有权，再逐字比对 ─────────────────────────────────
	// ⚠ 源也必须收回：比对要**读 data1**，只收回 data4 的话 CPU 一读源就违规、
	//   拿回 0，于是"64 个字全不一致"。踩过。
	li   r5, 0x00             // 两块都收回，全归 CPU
	sw   r5, 0x00(r9)

	li   r12, 0               // 比对失败字数
	li   r1, 0x4000           // 源
	lui  r13, 0xA             // 目标 = 0xA000
	li   r3, 64
cmp_lp:
	lw   r14, 0(r1)
	lw   r15, 0(r13)
	bneq r14, r15, @cmp_bad
	beq  r0, r0, @cmp_nxt
cmp_bad:
	addi r12, r12, 1
cmp_nxt:
	addi r1, r1, 4
	addi r13, r13, 4
	addi r3, r3, -1
	bneq r3, r0, @cmp_lp

	sw   r12, 0(r10)          // [0x1014] = 失败字数（期望 0）
	addi r10, r10, 4
	lui  r1, 0xA
	lw   r6, 0(r1)
	sw   r6, 0(r10)           // [0x1018] = data4[0]   期望 0xA5A50000
	addi r10, r10, 4
	lui  r1, 0xA
	lw   r6, 0xFC(r1)         // 0xA000 + 63*4 = 0xA0FC
	sw   r6, 0(r10)           // [0x101C] = data4[63]  期望 0xA5A5003F
	addi r10, r10, 4

// ── 6) 收工 ────────────────────────────────────────────────────────────
	li   r15, 0xAA            // marker：tb 靠它判"跑完了"
end:
	jal  zero, r0, @end
