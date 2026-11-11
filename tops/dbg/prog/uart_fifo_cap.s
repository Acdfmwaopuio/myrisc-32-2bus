//=============================================================================
// uart_fifo_cap.s -- 板测：uart_dev 的三个 FIFO 只读寄存器
//                     +0x0C TXREM / +0x10 RXREM / +0x14 FICAP
//
//   python3 tops/dbg/uart_fifo_cap_check.py      # 主机侧：下程序、跑、读结果
//
// 前提
// ----
//   * 比特流里带 uart_dev（Makefile 的 -D USE_USART），且是**带 TXREM/RXREM/
//     FICAP 的新版**（2026-11）；
//   * 用户串口 pin73(tx) <-> pin74(rx) **回环接线**：程序发出去的字节会被
//     自己收回来，所以 RXREM 可以被确定性地驱动。
//
// 语义（务必记牢）
// ----------------
//   三个寄存器都是只读。TXREM/RXREM 是"**还能再装几个**"，不是"已经用了多少"：
//       空 FIFO = 2047、满 FIFO = 0、已用 = 2047 - REM
//   2047 而不是 2048：11 位指针 + 2048 深存储，满判据浪费 1 格。
//
// 结果的"确定值"是怎么来的
// ------------------------
//   一帧 = 10*(DIV+1) 拍。DIV=233 -> 2340 拍；DIV=1000 -> 10010 拍。
//   * T5 写 8 个字节：写循环只要 ~100 拍，远小于一帧，期间**只有第 1 个字节**
//     被弹进移位寄存器（tx_start 一起帧就弹），所以 FIFO 里恰好 7 个 ->
//     TXREM = 2047-7 = **2040**。
//   * T2 发 2111 字节（> 2047）并等 tx_empty：RX FIFO 一定被灌满（多出来的
//     静默丢弃）-> RXREM = **0**。之后读空 2047 个 -> 回 **2047**。
//   * T8 在 DIV=1000 下灌满 TX -> TXREM = **0**（一帧 10010 拍，读寄存器
//     的那几拍里不会有字节排走）。
//
// 结果块 @0x300（13 个字 + marker，主机 HALT 后 BURST_R 读回）：
//   +0x00 FICAP        +0x04 TXREM 空闲      +0x08 RXREM 空闲
//   +0x0C RXREM RX满   +0x10 TXREM 排空后    +0x14 RXREM 读空后
//   +0x18 TXREM 写8个  +0x1C RXREM 收8个     +0x20 RXREM 读8个后
//   +0x24 TXREM 再排空 +0x28 TXREM TX满      +0x2C FICAP 再读
//   +0x30 marker 0x5A5A  +0x34 灌满时的 STAT  +0x38 清场前的 RXREM（诊断）
//=============================================================================

	.org 0x00000000
start:
	li   r9, -0x0C00        // uart_dev = 0xFFFF_F400
	li   r12, 0x300         // 结果块

	// ---- P0 清场 ----
	//   ⚠ 两层要分清（2026-11 板上实测踩过）：
	//     1) DM 的 0x32 RESET 只驱动 cpu_rst：soc_v2 里只有 CPU 收
	//        `rst | dbg_cpu_rst`，uart_dev 收的是 **SoC 上电复位 rst**。所以
	//        DM RESET 之后 uart 的**指针寄存器**（queue_head/queue_tail）都没动
	//        —— 上一次运行留下的"未读字节"仍然算数（实测 RXREM 读回 2010）。
	//        （"复位"在这里只意味着 CPU 从 PC=0 重跑，不意味着外设状态归零。）
	//     2) FIFO 的存储体（dualport_mem 的 mem）**本来就没有复位路径** —— 它是
	//        BSRAM，硬件上复位不了，`initial` 只对仿真有效。就算 SoC 的 rst 拉
	//        一次，清的也只是指针，mem 里的旧内容照旧留着；这不影响功能，因为
	//        空/满只看指针，空时读 DATA 被 rx_req 门控返回 0（见 fifo_ctrl.v）。
	//   所以这里必须自己把状态清干净：
	//       1) DIV=1（最快）把遗留 TX 队列排空 —— 只看 tx_empty，不管 RX 收得对不对；
	//       2) 再把 RX FIFO 读空，直到 RXREM 回到容量。
	//   实测第一次不经清场时 RXREM_idle 读回 2010（= 遗留 37 字节）。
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

	// ---- T1 空闲时的三个只读寄存器 ----
	lw   r2, 0x14(r9)       // FICAP（容量常量）
	sw   r2, 0x00(r12)
	lw   r3, 0x0C(r9)       // TXREM（此时两 FIFO 都空）
	sw   r3, 0x04(r12)
	lw   r4, 0x10(r9)       // RXREM
	sw   r4, 0x08(r12)

	// ---- T2 发 2111 字节（> 2047，保证 RX FIFO 满），然后等 TX 排空 ----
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

	// ---- T3 RX 满 => RXREM=0；TX 排空 => TXREM=2047 ----
	lw   r3, 0x10(r9)
	sw   r3, 0x0C(r12)      // 期望 0
	lw   r4, 0x0C(r9)
	sw   r4, 0x10(r12)      // 期望 2047

	// ---- T4 把 RX 读空（恰好 2047 个）：RXREM 回 2047 ----
	li   r5, 2047
drain_loop:
	lw   r6, 0x00(r9)       // 读 DATA = 弹一个（非空时才弹）
	subi r5, r5, 1
	bneq r5, r0, @drain_loop
	lw   r3, 0x10(r9)
	sw   r3, 0x14(r12)      // 期望 2047

	// ---- T5 慢波特率下写 8 个字节：只有第 1 个被弹出 => TXREM=2040 ----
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

	// ---- T6 等这 8 个字节环回：RXREM=2039 ----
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

	// ---- T7 再等一次 TX 排空：TXREM 回 2047 ----
wait_txempty2:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20
	beq  r6, r0, @wait_txempty2
	lw   r4, 0x0C(r9)
	sw   r4, 0x24(r12)      // 期望 2047

	// ---- T8 灌满 TX FIFO：TXREM=0（DIV=1000，满状态能稳定观察）----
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
