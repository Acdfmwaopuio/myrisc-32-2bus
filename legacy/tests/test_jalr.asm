// JALR 测试 - 仅测试汇编编码
// jalr rd, rs1, imm16  → 编码: I-type {opcode, rd, rs1, imm}
// 伪指令:
//   ret    = jalr r0, r1, 0
//   jr rs  = jalr r0, rs, 0
//   call @t = jalr r1, r0, @t

.org 0x0000

    // test1: jalr ra, zero, #imm  (PC-relative call)
    // 编码: opcode=0x20, rd=1(ra), rs1=0(zero), imm16
    jalr r1, r0, 256

    // test2: ret = jalr r0, r1, 0
    // 编码: opcode=0x20, rd=0(zero), rs1=1(ra), imm=0
    jalr r0, r1, 0

    // test3: jr rs = jalr r0, rs, 0
    // 编码: opcode=0x20, rd=0(zero), rs1=rs, imm=0
    jalr r0, r5, 0

    // test4: jalr general form
    // 编码: opcode=0x20, rd=r7, rs1=r3, imm=0x10
    jalr r7, r3, 16

halt:
    nop
