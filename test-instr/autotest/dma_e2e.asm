//=============================================================================
// dma_e2e.asm -- 端到端：CPU **真的去使用** DMA（不是组件级单测）
//
// 与 dma_tb.v 的分工
// ------------------
//   dma_tb.v  : 只例化 dma_ctrl，tb 自带一个小译码器当北桥 —— 验"引擎搬得对不对"
//   本程序    : 走**整个 SoC**（CPU → 北桥 → dma_ctrl → 北桥 → 设备），
//               验"程序能不能把 DMA 用起来、用对、用坏时会不会卡死"
//
// 它做的事（四段）
// ----------------
//   1. CPU 把源数据填进 data1、把目标 data4 清零（此刻两块都还归 CPU）
//   2. **故意违规**：不给所有权就启动 —— 期望 DMA 第一笔读就被拒、
//      STAT.err=1、data4 一个字节都没被写、PERR 记下"设备 1 / 违规方是 DMA"
//   3. **正常搬运**：OWN 把 data1 与 data4 交给 DMA，启动，轮询 busy，
//      顺便数轮询圈数（判据 B：等待期间 CPU 确实在跑，没有停摆）
//   4. **收回所有权**再把 data4 读回来逐字比对（这正是 §2.3 的
//      "填 → 交 → 启动 → 完成 → 收回"）
//
// 为什么源和目标都必须先交给 DMA
// ------------------------------
//   DMA 搬运时**两侧都是它自己在访存**，所以 data1（源）和 data4（目标）都得
//   是 own=1。代价是搬完之后 CPU 读不了 data4 —— 必须先写 OWN 收回来。
//   这不是缺陷，就是排他所有权的语义（§2.2）。
//
// 结果字（全部写在 block0 的 0x1000 起，共 8 个字）
// ---------------------------------------------------------------------------
//   +0x00 [0] 违规后的 STAT      期望 err=1(bit2)、done=0(bit1)、busy=0(bit0)
//   +0x04 [1] PERR               期望 valid=1(bit15)、dev=1、is_dma=1(bit4)、is_cpu=0
//   +0x08 [2] 违规后的 data4[0]  期望 0（一个字都没写进去）
//   +0x0C [3] 正常搬运后的 STAT  期望 done=1(bit1)、busy=0、err=0
//   +0x10 [4] 等待期间的轮询圈数 期望 > 3（判据 B）
//   +0x14 [5] 比对失败字数       期望 0
//   +0x18 [6] data4[0]           期望 0xA5A50000
//   +0x1C [7] data4[63]          期望 0xA5A5003F
//
// 寄存器分工
// ---------------------------------------------------------------------------
//   r4  = DMA 寄存器基址 0xFFFF_FC00     r9  = bus_ctrl_reg 基址 0xFFFF_FC20
//   r10 = 结果字写入指针                 r11 = 轮询圈数
//   r12 = 比对失败字数                   r15 = 结束 marker 0xAA
//
// 汇编/运行
// ---------
//   bash test-instr/autotest/run_dma_e2e.sh
//=============================================================================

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
