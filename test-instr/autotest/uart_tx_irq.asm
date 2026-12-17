
	.org 0x00000000
start:
	li   r9, -0x0C00        // uart_dev  0xFFFFF400
	li   r10, -0x1000       // intr_ctrl 0xFFFFF000

	// 1) uart DIV = 8（一帧 90 拍 > CPU 写一字节 ~60 拍）
	li   r1, 8
	sw   r1, 0x04(r9)

	// 2) intr_ctrl：irq5 = UART TX 缓冲区水位（复位值 = 排空）
	li   r1, 0x100
	sw   r1, 0x34(r10)      // isr_addr[5]（0x20 + 4*5 = 0x34）
	li   r1, 0x20
	sw   r1, 0x04(r10)      // isr_en = bit5
	li   r1, 0x20
	sw   r1, 0x08(r10)      // isr_trig_type = bit5：上跳沿 = "一次发送完成事件" 
	li   r1, 1
	sw   r1, 0x00(r10)      // global_en = 1

	// 3) 连写 3 个字节（等 tx_ready）
	li   r2, 0x41           // 'A'
	li   r3, 3
wloop:
	lw   r4, 0x08(r9)       // STAT
	andi r4, r4, 1          // tx_ready
	beq  r4, r0, @wloop
	sw   r2, 0x00(r9)       // DATA
	addi r3, r3, -1
	bneq r3, r0, @wloop

	// 4) 等 STAT[5] = tx_empty（最后一个字节的停止位发完）
wempty:
	lw   r4, 0x08(r9)
	andi r4, r4, 0x20
	beq  r4, r0, @wempty

	li   r5, 0x3F0
	li   r1, 0x5A5A
	sw   r1, 0x00(r5)       // 主程序证据字：跑完 + 看到过 tx_empty
spin:
	beq  r0, r0, @spin

/* ISR @0x100（irq5 = UART TX 水位：这里按"发送完成事件"用） */
	.org 0x100
isr:
	li   r5, 0x3F4
	li   r1, 0xA5
	sw   r1, 0x00(r5)       // ISR 证据字
	li   r6, -0x1000
	li   r1, 0x20
	sw   r1, 0x0C(r6)       // W1C：写 1 清 irq5 挂起位
	iret
