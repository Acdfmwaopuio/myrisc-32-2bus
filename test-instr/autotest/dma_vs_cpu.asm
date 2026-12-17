
	.org 0x00
start:
	li   r6, 0x1000         // r6 = 源数据基址（tb 在 0x1000 预置样本）
	li   r7, 100            // r7 = 样本数（⚠ 必须和 tb 里的 NCPY 一致）

loop:
	lw   r4, 0(r6)          // 读一个样本
	sw   r4, -0x800(r0)     // 写到 GPIO 0xFFFF_F800（dst 固定 = 波形输出）
	addi r6, r6, 4          // 源指针 +4
	addi r7, r7, -1         // 计数 -1
	bneq r7, r0, @loop      // 没搬完就继续

	// 搬完：绕着自己转，方便 host / tb 夹住这一段计时
hang:
	jal  zero, r0, @hang
