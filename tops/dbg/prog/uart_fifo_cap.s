
	.org 0x00000000
start:
	li   r9, -0x0C00        // uart_dev = 0xFFFF_F400
	li   r12, 0x300         // 结果块

	li   r1, 1
	sw   r1, 0x04(r9)       // DIV=1：快速排空遗留 TX 队列
wait_txempty_p0:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20       // bit5 = tx_empty
	beq  r6, r0, @wait_txempty_p0
	lw   r3, 0x10(r9)
	sw   r3, 0x38(r12)      // 清场前的 RXREM（诊断）
drain_rx_p0:
	lw   r6, 0x00(r9)       // 读一个（空读回 0 且不弹出，安全）
	lw   r3, 0x10(r9)
	li   r7, 2047
	beq  r3, r7, @p0_done
	beq  r0, r0, @drain_rx_p0
p0_done:

	li   r1, 233
	sw   r1, 0x04(r9)       // DIV=233：27MHz -> 115200（一帧 2340 拍）

	// T1 空闲时的三个只读寄存器
	lw   r2, 0x14(r9)       // FICAP（容量常量）
	sw   r2, 0x00(r12)
	lw   r3, 0x0C(r9)       // TXREM（此时两 FIFO 都空）
	sw   r3, 0x04(r12)
	lw   r4, 0x10(r9)       // RXREM
	sw   r4, 0x08(r12)

	// T2 发 2111 字节（> 2047，保证 RX FIFO 满），然后等 TX 排空
	li   r5, 2111
send_loop:
wait_txrdy:
	lw   r6, 0x08(r9)       // STAT
	andi r6, r6, 1          // bit0 = tx_ready（TX FIFO 未满）
	beq  r6, r0, @wait_txrdy
	li   r7, 0x55
	sw   r7, 0x00(r9)       // 写 DATA = 入 TX FIFO 一个字节
	subi r5, r5, 1
	bneq r5, r0, @send_loop
wait_txempty:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20       // bit5 = tx_empty（FIFO 空 且 发送器空闲）
	beq  r6, r0, @wait_txempty

	// T3 RX 满 => RXREM=0；TX 排空 => TXREM=2047
	lw   r3, 0x10(r9)
	sw   r3, 0x0C(r12)      // 期望 0
	lw   r4, 0x0C(r9)
	sw   r4, 0x10(r12)      // 期望 2047

	// T4 把 RX 读空（恰好 2047 个）：RXREM 回 2047
	li   r5, 2047
drain_loop:
	lw   r6, 0x00(r9)       // 读 DATA = 弹一个（非空时才弹）
	subi r5, r5, 1
	bneq r5, r0, @drain_loop
	lw   r3, 0x10(r9)
	sw   r3, 0x14(r12)      // 期望 2047

	// T5 慢波特率下写 8 个字节：只有第 1 个被弹出 => TXREM=2040
	li   r1, 1000
	sw   r1, 0x04(r9)       // DIV=1000（一帧 10010 拍，远大于写完 8 个字节的时间）
	li   r5, 8
send8:
wait_txrdy8:
	lw   r6, 0x08(r9)
	andi r6, r6, 1
	beq  r6, r0, @wait_txrdy8
	li   r7, 0x66
	sw   r7, 0x00(r9)
	subi r5, r5, 1
	bneq r5, r0, @send8
	lw   r4, 0x0C(r9)
	sw   r4, 0x18(r12)      // 期望 2040

	// T6 等这 8 个字节环回：RXREM=2039
	//   8 帧 = 80080 拍；每轮约 20 拍，20000 轮足够（别用 4000，不够）。
	li   r5, 20000
wait_rxrem:
	subi r5, r5, 1
	beq  r5, r0, @rxrem_done
	lw   r3, 0x10(r9)
	li   r7, 2039
	beq  r3, r7, @rxrem_done
	beq  r0, r0, @wait_rxrem
rxrem_done:
	sw   r3, 0x1C(r12)      // 期望 2039
	li   r5, 8
drain8:
	lw   r6, 0x00(r9)
	subi r5, r5, 1
	bneq r5, r0, @drain8
	lw   r3, 0x10(r9)
	sw   r3, 0x20(r12)      // 期望 2047

	// T7 再等一次 TX 排空：TXREM 回 2047
wait_txempty2:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20
	beq  r6, r0, @wait_txempty2
	lw   r4, 0x0C(r9)
	sw   r4, 0x24(r12)      // 期望 2047

	// T8 灌满 TX FIFO：TXREM=0（DIV=1000，满状态能稳定观察）
fill_tx:
	lw   r6, 0x08(r9)
	andi r6, r6, 1
	beq  r6, r0, @tx_full
	li   r7, 0x77
	sw   r7, 0x00(r9)
	beq  r0, r0, @fill_tx
tx_full:
	lw   r6, 0x08(r9)
	sw   r6, 0x34(r12)      // 灌满时的 STAT：bit0 应为 0
	lw   r4, 0x0C(r9)
	sw   r4, 0x28(r12)      // 期望 0
	lw   r2, 0x14(r9)
	sw   r2, 0x2C(r12)      // FICAP 再读：仍是 2047

	li   r7, 0x5A5A
	sw   r7, 0x30(r12)      // marker：主机看这个判断程序跑完了

done:
	beq  r0, r0, @done
