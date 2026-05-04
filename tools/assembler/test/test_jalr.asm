// 汇编器测试：JALR 指令编码
// 测试目标：验证 jalr 的 I-type 编码正确

.org 0x0000

    // test: jalr ra, zero, imm (call 伪指令)
    jalr r1, r0, 256

    // test: ret = jalr r0, r1, 0
    jalr r0, r1, 0

    // test: jr rs = jalr r0, rs, 0
    jalr r0, r5, 0

    // test: general jalr rd, rs1, imm
    jalr r7, r3, 16

halt:
    nop
