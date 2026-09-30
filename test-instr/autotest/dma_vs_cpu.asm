	//=========================================================================
	// dma_vs_cpu.asm -- CPU 版「RAM -> GPIO」拷贝循环（性能基线）
	//
	//   用途：量出"用 CPU 搬数据到 GPIO"的拍数/样本，作为 DMA 的对照组。
	//   配套：test-instr/autotest/dma_vs_cpu_tb.v + run_dma_vs_cpu.sh
	//
	//   ⚠ 这支程序要能被仿真和真板**共用**（doc/dma-design.md P5 的上机测量
	//     要用同一份），所以只依赖两件事：RAM 里 0x1000 处的源数据、GPIO 地址。
	//     内存图如果按 §3.5 调整，这两处要跟着改：
	//       * 源数据 0x1000 → 新图下 block0 是 16K，地址仍然有效
	//       * GPIO 0x1_0800 → 0xFFFF_F800（写起来就是 -0x800(r0)）
	//
	//   循环体 5 条指令，逐条实测代价（含取指）：
	//       lw   14 拍      sw   12 拍     addi  9 拍     bneq  10 拍
	//     合计 54 拍/样本；其中取指 8 拍/条，占 40/54 = 74%。
	//     这就是"CPU 搬数据慢"的全部原因 —— 不是搬得慢，是取指贵。
	//
	//   汇编：
	//     tools/assembler/bin/myrisc32-none-abi-as \
	//          -i test-instr/autotest/dma_vs_cpu.asm -o /tmp/dma_vs_cpu.hex -f hex
	//=========================================================================

	.org 0x00
start:
	lui  r5, 0x10           // r5 = 0x0001_0000
	addi r5, r5, 0x800      // r5 = 0x0001_0800  GPIO

	li   r6, 0x1000         // r6 = 源数据基址（tb 在 0x1000 预置样本）
	li   r7, 100            // r7 = 样本数（⚠ 必须和 tb 里的 NCPY 一致）

loop:
	lw   r4, 0(r6)          // 读一个样本
	sw   r4, 0(r5)          // 写到 GPIO（dst 固定 = 波形输出）
	addi r6, r6, 4          // 源指针 +4
	addi r7, r7, -1         // 计数 -1
	bneq r7, r0, @loop      // 没搬完就继续

	// 搬完：绕着自己转，方便 host / tb 夹住这一段计时
hang:
	jal  zero, r0, @hang
