//=============================================================================
// dma_uart_tx.s -- DMA **直接**把字节灌进 uart_dev 的 TX（DMA -> UART 发送）测试
//
//   python3 tops/dbg/dma_uart_check.py        # 主机侧：下程序、设参数、跑三种情形
//
// 为什么要有这个测试
// ------------------
//   DMA 是通用总线主机，"能不能搬串口"是**所有权**问题，"搬得对不对"是**节拍**
//   问题（doc/dma-design.md §7.9）。DMA 目前**没有 DREQ / pace 输入**，所以它只会
//   全速搬（~6 拍/字）；uart_dev 的 TX FIFO 满时**静默丢弃**写入。于是：
//     * 整块 ≤ 2047 字节（FIFO 深度）→ 全部入队、能全发出去；
//     * 整块 > 2047 字节 → 超出的部分被静默丢掉（总线不报错、DMA 也收不到 error）。
//   本程序就是把这三种情形量出来（整块小 / 整块大 / 分块+等排空）。
//
// 参数（主机用 BURST_W 写，复位不清 RAM）：
//   0x3F0 = len    传输次数（每次写 1 个字 = uart 发 1 个字节，取低 8 位）
//   0x3F4 = chunk  0 = 一次性整块；>0 = 分块大小（要求 len % chunk == 0）
//
// 结果块 @0x300（10 个字，主机 HALT 后 BURST_R 读回）：
//   +0x00 CNT（DMA 完成的传输次数；末笔不自增，期望 len-1）
//   +0x04 DMA STAT（bit1 done, bit2 err）
//   +0x08 dma_cycles = t0-t1（t1 到"最后一次 DMA 搬完"）
//   +0x0C drain_cycles = t1-t2（等到 tx_empty）
//   +0x10 total = t0-t2（≈ 真上线的字节数 × 2340 拍/帧）
//   +0x14 结束 STAT（bit5 = tx_empty）
//   +0x18 marker 0x5A5A
//   +0x1C bus_ctrl PERR（有没有 DMA/CPU 违规）
//   +0x20 len     +0x24 chunk（回读参数，确认主机写进来了）
//
// 时序：DIV=233（27 MHz -> 115200），一帧 = 10*(233+1) = **2340 拍**，
//       所以"线上真的发出去多少字节" = total / 2340。
//
// ⚠ 分块模式每块之间要把 OWN 还给 CPU 才能读 uart STAT（DMA 拥有 uart 时
//   CPU 读 0xFFFF_F400 会被北桥判违规、记 PERR）。
//=============================================================================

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

	// ---- 读主机给的参数 ----
	li   r11, 0x3F0
	lw   r14, 0x00(r11)     // r14 = len（剩余传输次数）
	lw   r13, 0x04(r11)     // r13 = chunk（0 = 一次性）

	// ---- DMA 静态配置 ----
	li   r1, 0x4000
	sw   r1, 0x00(r8)       // SRC  = data1
	li   r1, -0x0C00
	sw   r1, 0x04(r8)       // DST  = 0xFFFFF400（uart DATA）
	sw   r0, 0x14(r8)       // SRC_INC = 0（源固定）
	sw   r0, 0x18(r8)       // DST_INC = 0（固定打 DATA）

	// ---- 定时器：自由向下计数 ----
	li   r1, -1
	sw   r1, 0x04(r12)      // LOAD
	sw   r0, 0x08(r12)      // COUNT=0
	li   r1, 1
	sw   r1, 0x00(r12)      // EN=1（COUNT==0 时自动装载）
	sw   r0, 0x0C(r12)      // 清 EXPIRED
	lw   r5, 0x08(r12)      // t0

	beq  r13, r0, @single

//=============================================================================
// 分块模式：每块 chunk 个传输；块间等 tx_empty 再发下一块
//=============================================================================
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

//=============================================================================
// 一次性整块模式
//=============================================================================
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

//=============================================================================
// 等线上彻底排空 -> 结果块
//=============================================================================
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
