//=============================================================================
// uart_tx_irq.asm -- irq5（UART TX 缓冲区"排空"水位）的最小 SoC 级验证程序
//
//   配合 uart_tx_irq_tb.v / run_uart_irq.sh。测的是"整条链"：
//     写 DATA -> TX FIFO 排空（TXWMK 复位值 = 2047 = 排空）
//     -> uart_dev.irq_tx（**电平**）-> irq_map[5] -> intr_ctrl 挂 irqs[5]
//     -> CPU 进 ISR @0x100 -> ISR 里 W1C 清挂起 -> iret 返回 -> **不再重入**
//
//   为什么"不再重入"：irq5 是电平（TX 排空时一直为 1），所以这里把
//   isr_trig_type 的 bit5 配成 **1 = 上跳沿**——"一次发送完成事件"。若配成
//   电平，ISR 里 W1C 之后条件还在（FIFO 仍是空的），挂起位会被立刻重新置起；
//   电平模式下的规矩是 ISR 必须让条件消失（关 isr_en 或继续写数据）。
//
//   程序做四件事：
//     1) uart DIV=8（位周期 9 拍，一帧 90 拍）。**不能取 DIV=1**：CPU 写一个
//        字节要 ~60 拍（6 条指令），而 DIV=1 一帧只有 20 拍 —— 写第二个字节前
//        TX 已经排空了，于是"每写一个字节就 drain 一次"，会看到 3 次
//        tx_empty 上升沿（那是电平的正常语义，不是 bug）。DIV=8 让线速慢于
//        CPU，FIFO 一直不空，整批只在最后 drain 一次 —— 这才是上板时的情形
//        （DIV=233 一帧 2340 拍，CPU 一字节 ~66 拍）。
//     2) intr_ctrl：isr_addr[5]=0x100、isr_en=bit5、global_en=1，
//        trig_type 的 bit5 配成 1（上跳沿）：把"电平水位"当成"完成事件"用。
//     3) 连写 3 个字节，然后轮询 STAT[5]（tx_empty）；
//     4) 看到 tx_empty=1 后写主程序证据字，然后自旋等 ISR。
//
//   结果（tb 用 memw 读）：
//     0x3F0 = 0x5A5A  主程序跑完，且确实看到过 tx_empty=1
//     0x3F4 = 0x0000_00A5  ISR 进来过（0xA5 是 16 位立即数能装下的小常量）
//=============================================================================

	.org 0x00000000
start:
	li   r9, -0x0C00        // uart_dev  0xFFFFF400
	li   r10, -0x1000       // intr_ctrl 0xFFFFF000

	// ---- 1) uart DIV = 8（一帧 90 拍 > CPU 写一字节 ~60 拍）----
	li   r1, 8
	sw   r1, 0x04(r9)

	// ---- 2) intr_ctrl：irq5 = UART TX 缓冲区水位（复位值 = 排空）----
	li   r1, 0x100
	sw   r1, 0x34(r10)      // isr_addr[5]（0x20 + 4*5 = 0x34）
	li   r1, 0x20
	sw   r1, 0x04(r10)      // isr_en = bit5
	li   r1, 0x20
	sw   r1, 0x08(r10)      // isr_trig_type = bit5：上跳沿 = "一次发送完成事件" 
	li   r1, 1
	sw   r1, 0x00(r10)      // global_en = 1

	// ---- 3) 连写 3 个字节（等 tx_ready）----
	li   r2, 0x41           // 'A'
	li   r3, 3
wloop:
	lw   r4, 0x08(r9)       // STAT
	andi r4, r4, 1          // tx_ready
	beq  r4, r0, @wloop
	sw   r2, 0x00(r9)       // DATA
	addi r3, r3, -1
	bneq r3, r0, @wloop

	// ---- 4) 等 STAT[5] = tx_empty（最后一个字节的停止位发完）----
wempty:
	lw   r4, 0x08(r9)
	andi r4, r4, 0x20
	beq  r4, r0, @wempty

	li   r5, 0x3F0
	li   r1, 0x5A5A
	sw   r1, 0x00(r5)       // 主程序证据字：跑完 + 看到过 tx_empty
spin:
	beq  r0, r0, @spin

//=============================================================================
// ISR @0x100（irq5 = UART TX 水位：这里按"发送完成事件"用）
//=============================================================================
	.org 0x100
isr:
	li   r5, 0x3F4
	li   r1, 0xA5
	sw   r1, 0x00(r5)       // ISR 证据字
	li   r6, -0x1000
	li   r1, 0x20
	sw   r1, 0x0C(r6)       // W1C：写 1 清 irq5 挂起位
	iret
