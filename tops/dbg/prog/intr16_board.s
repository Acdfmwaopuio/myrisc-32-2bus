
	.org 0x00000000
start:
	li   r9, -0x1000        // intr_ctrl = 0xFFFF_F000
	li   r10, -0x0C00       // uart_dev  = 0xFFFF_F400
	li   r12, 0x300         // 结果块

	sw   r0, 0x00(r9)       // global_en = 0
	sw   r0, 0x04(r9)       // isr_en = 0
	sw   r0, 0x08(r9)       // trig_type = 0
	li   r1, -1
	sw   r1, 0x0C(r9)       // W1C：清所有挂起位（16 位全 1）
	li   r1, 1
	sw   r1, 0x04(r10)      // DIV=1，快速排空遗留 TX 队列
wait_tx0:
	lw   r3, 0x08(r10)
	andi r3, r3, 0x20       // bit5 = tx_empty
	beq  r3, r0, @wait_tx0
	li   r7, 2047
drain_rx0:
	lw   r3, 0x10(r10)      // RXREM
	beq  r3, r7, @p0_done
	lw   r4, 0x00(r10)      // 读一个（空时被门控返回 0，无副作用）
	beq  r0, r0, @drain_rx0
p0_done:

// ── A) intr_ctrl 16 源基本检查 ──────────────────────────────────────────
	lw   r3, 0x10(r9)       // 无挂起时的 INTR_ID
	sw   r3, 0x00(r12)      // 期望 15
	li   r1, 0x1111
	sw   r1, 0x20(r9)       // isr_addr[0]
	lw   r3, 0x20(r9)
	sw   r3, 0x04(r12)      // 期望 0x1111
	li   r1, 0x2222
	sw   r1, 0x5C(r9)       // isr_addr[15]（0x20 + 4*15）
	lw   r3, 0x5C(r9)
	sw   r3, 0x08(r12)      // 期望 0x2222
	li   r1, 0x3333
	sw   r1, 0x60(r9)       // 越界（index 16）：应被忽略
	lw   r3, 0x60(r9)
	sw   r3, 0x0C(r12)      // 期望 0
	lw   r3, 0x5C(r9)
	sw   r3, 0x10(r12)      // 期望仍是 0x2222（越界写没串到最后一格）
	lw   r3, 0x04(r9)       // isr_en 复位值
	sw   r3, 0x14(r12)      // 期望 0
	lw   r3, 0x0C(r9)       // 挂起位全清后
	sw   r3, 0x18(r12)      // 期望 0

// ── B) UART 水位寄存器 ─────────────────────────────────────────────────
	lw   r3, 0x18(r10)      // TXWMK
	sw   r3, 0x1C(r12)      // 期望 2047（排空）
	lw   r3, 0x1C(r10)      // RXWMK
	sw   r3, 0x20(r12)      // 期望 2047（收满）
	li   r1, 1535
	sw   r1, 0x18(r10)
	lw   r3, 0x18(r10)
	sw   r3, 0x24(r12)      // 期望 1535
	li   r1, 1
	sw   r1, 0x1C(r10)
	lw   r3, 0x1C(r10)
	sw   r3, 0x28(r12)      // 期望 1
	li   r1, 2047
	sw   r1, 0x18(r10)      // 恢复复位值
	sw   r1, 0x1C(r10)
	lw   r3, 0x08(r10)      // STAT：bit6=tx_wmk、bit7=rx_wmk
	sw   r3, 0x2C(r12)      // 期望 (v & 0xC0) == 0x40

// ── C) 固定优先级（真进探针 ISR @0x520）────────────────────────────────
//   先把会被置位的号（2/4/6/9）的向量表项都指向探针，否则一跳就到 0。
	li   r1, 0x520
	sw   r1, 0x28(r9)       // isr_addr[2]
	sw   r1, 0x30(r9)       // isr_addr[4]
	sw   r1, 0x38(r9)       // isr_addr[6]
	sw   r1, 0x44(r9)       // isr_addr[9]
	// 第一次：irq4 | irq6
	li   r1, 0x50
	sw   r1, 0x10(r9)       // 软件置挂起（绕过 isr_en，直接让 intr 变高）
	li   r6, 30000
probe_wait1:
	lw   r3, 0x34(r12)      // probe_cnt
	li   r5, 1
	beq  r3, r5, @probe_done1
	addi r6, r6, -1
	bneq r6, r0, @probe_wait1
	beq  r0, r0, @after_probe   // 超时：跳过，主机看 probe_cnt 判 FAIL
probe_done1:
	// 第二次：irq2 | irq9（必须等第一次真的清完再置，否则会并在一起）
	li   r1, 0x204
	sw   r1, 0x10(r9)
	li   r6, 30000
probe_wait2:
	lw   r3, 0x34(r12)
	li   r5, 2
	beq  r3, r5, @after_probe
	addi r6, r6, -1
	bneq r6, r0, @probe_wait2
after_probe:

// ── D) 真中断：TX 排空水位（irq5，上跳沿）→ ISR @0x400 → iret ─────────
	li   r1, 1000
	sw   r1, 0x04(r10)      // DIV=1000（一帧 10010 拍，远慢于 CPU 的配置动作）
	li   r2, 0x41           // 'A'
	li   r3, 3
wloop:
	lw   r4, 0x08(r10)
	andi r4, r4, 1          // tx_ready
	beq  r4, r0, @wloop
	sw   r2, 0x00(r10)      // DATA
	addi r3, r3, -1
	bneq r3, r0, @wloop
	// 配置 irq5：向量 → isr_en → trig_type(上跳沿) → 最后开全局。
	//   顺序有讲究：TX 还在发（irq_lines[5]=0），配完再等它排空，才有
	//   确定的 0→1 上跳沿；若先开全局，复位态"FIFO 本来就空"会立刻触发一次。
	li   r1, 0x400
	sw   r1, 0x34(r9)       // isr_addr[5] = 0x400
	li   r1, 0x20
	sw   r1, 0x04(r9)       // isr_en bit5
	sw   r1, 0x08(r9)       // trig_type bit5 = 1：上跳沿 = 一次"发送完成"事件
	li   r1, 1
	sw   r1, 0x00(r9)       // global_en = 1
we:
	lw   r4, 0x08(r10)
	andi r4, r4, 0x20       // tx_empty
	beq  r4, r0, @we
	li   r1, 1
	sw   r1, 0x3C(r12)      // 主程序确实看到过 tx_empty
	li   r5, 500            // 给 ISR 一点时间（中断在边界被接受）
dl:
	addi r5, r5, -1
	bneq r5, r0, @dl
	sw   r0, 0x00(r9)       // 关全局，避免后续干扰
	lw   r6, 0x0C(r9)       // ISR 里已 W1C 过，这里应读回 0
	sw   r6, 0x48(r12)
	lw   r6, 0x10(r9)       // 无挂起 → 15
	sw   r6, 0x4C(r12)

	li   r7, 0x5A5A
	sw   r7, 0x50(r12)
done:
	beq  r0, r0, @done

	.org 0x400
tx_isr:
	li   r11, 0x300
	lw   r13, 0x40(r11)     // tx_isr_cnt
	addi r13, r13, 1
	sw   r13, 0x40(r11)
	li   r14, 0x1234
	sw   r14, 0x44(r11)     // tx_isr_val
	li   r15, -0x1000
	li   r1, 0x20
	sw   r1, 0x0C(r15)      // W1C irq5
	iret

	.org 0x520
probe_isr:
	li   r15, -0x1000
	lw   r14, 0x10(r15)     // INTR_ID（挂起位还在，所以就是优先级结果）
	li   r11, 0x300
	lw   r13, 0x34(r11)     // probe_cnt
	addi r13, r13, 1
	sw   r13, 0x34(r11)
	li   r1, 1
	beq  r13, r1, @probe_first
	sw   r14, 0x38(r11)     // 第二次记录
	beq  r0, r0, @probe_clr
probe_first:
	sw   r14, 0x30(r11)     // 第一次记录
probe_clr:
	li   r1, -1
	sw   r1, 0x0C(r15)      // W1C 全部
	iret
