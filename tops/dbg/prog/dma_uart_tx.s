
	.org 0x00000000
start:
	li   r9, -0x0C00        // uart_dev  0xFFFF_F400
	li   r8, -0x400         // dma_ctrl  0xFFFF_FC00
	li   r10, -0x3E0        // bus_ctrl  0xFFFF_FC20（OWN / PERR）
	li   r12, -0x1400       // timer     0xFFFF_EC00

	li   r1, 233
	sw   r1, 0x04(r9)       // DIV：27MHz -> 115200（一帧 2340 拍）

	// 源缓冲：data1 的第一个字（低字节 0x41='A'）。
	// SRC_INC=0 让每次传输都读同一个字 —— 这里只关心"节拍/丢字节"，
	// 不关心数据内容；也顺便让整块测试不需要 len*4 字节的缓冲。
	li   r2, 0x4000
	li   r4, 0x4141
	sw   r4, 0x00(r2)

	// 读主机给的参数
	li   r11, 0x3F0
	lw   r14, 0x00(r11)     // r14 = len（剩余传输次数）
	lw   r13, 0x04(r11)     // r13 = chunk（0 = 一次性）

	// DMA 静态配置
	li   r1, 0x4000
	sw   r1, 0x00(r8)       // SRC  = data1
	li   r1, -0x0C00
	sw   r1, 0x04(r8)       // DST  = 0xFFFFF400（uart DATA）
	sw   r0, 0x14(r8)       // SRC_INC = 0（源固定）
	sw   r0, 0x18(r8)       // DST_INC = 0（固定打 DATA）

	// 定时器：自由向下计数
	li   r1, -1
	sw   r1, 0x04(r12)      // LOAD
	sw   r0, 0x08(r12)      // COUNT=0
	li   r1, 1
	sw   r1, 0x00(r12)      // EN=1（COUNT==0 时自动装载）
	sw   r0, 0x0C(r12)      // 清 EXPIRED
	lw   r5, 0x08(r12)      // t0

	beq  r13, r0, @single

/* 分块模式：每块 chunk 个传输；块间等 tx_empty 再发下一块 */
chunk_loop:
	li   r1, 0x42
	sw   r1, 0x00(r10)      // OWN：data1+usart1 归 DMA
	sw   r13, 0x08(r8)      // LEN = chunk
	li   r1, 0x11
	sw   r1, 0x0C(r8)       // CTL：en=1 | width=4B
cwb:                                    // 等 busy=1（别把"还没开始"当"搬完"）
	lw   r6, 0x10(r8)
	andi r6, r6, 1
	beq  r6, r0, @cwb
cwd:                                    // 等 busy=0
	lw   r6, 0x10(r8)
	andi r6, r6, 1
	bneq r6, r0, @cwd
	lw   r7, 0x08(r12)      // t1（最后一块搬完时就是最终值）
	sw   r0, 0x00(r10)      // OWN 还 CPU（才能读 STAT）
	sub  r14, r14, r13      // remaining -= chunk
	beq  r14, r0, @final    // 最后一块：直接去等最终排空
cwempty:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20       // STAT[5] = tx_empty
	beq  r6, r0, @cwempty
	beq  r0, r0, @chunk_loop

/* 一次性整块模式 */
single:
	li   r1, 0x42
	sw   r1, 0x00(r10)
	sw   r14, 0x08(r8)      // LEN = len
	li   r1, 0x11
	sw   r1, 0x0C(r8)
swb:
	lw   r6, 0x10(r8)
	andi r6, r6, 1
	beq  r6, r0, @swb
swd:
	lw   r6, 0x10(r8)
	andi r6, r6, 1
	bneq r6, r0, @swd
	lw   r7, 0x08(r12)      // t1
	sw   r0, 0x00(r10)      // OWN 还 CPU

/* 等线上彻底排空 -> 结果块 */
final:
	lw   r6, 0x08(r9)
	andi r6, r6, 0x20
	beq  r6, r0, @final
	lw   r6, 0x08(r12)      // t2

	li   r11, 0x300
	lw   r1, 0x1C(r8)
	sw   r1, 0x00(r11)      // CNT
	lw   r1, 0x10(r8)
	sw   r1, 0x04(r11)      // DMA STAT
	sub  r1, r5, r7
	sw   r1, 0x08(r11)      // dma_cycles
	sub  r1, r7, r6
	sw   r1, 0x0C(r11)      // drain_cycles
	sub  r1, r5, r6
	sw   r1, 0x10(r11)      // total
	lw   r1, 0x08(r9)
	sw   r1, 0x14(r11)      // 结束 STAT
	lw   r1, 0x04(r10)
	sw   r1, 0x1C(r11)      // PERR
	li   r1, 0x3F0
	lw   r1, 0x00(r1)       // 回读 len（上面 r1 被用了，重新取）
	sw   r1, 0x20(r11)
	li   r1, 0x3F0
	lw   r1, 0x04(r1)
	sw   r1, 0x24(r11)
	li   r1, 0x5A5A
	sw   r1, 0x18(r11)      // marker
spin:
	beq  r0, r0, @spin
