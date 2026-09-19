// MyRISC-32 测试程序
// 支持指令：addi, add, lw, sw, beq, nop, iret
.org 0

main:
    addi    r1, r2, 0x1234
    addi    r3, r4, 0x5678
    add     r1, r2, r3
    
    lw      r4, 256(r0)
    sw      r4, 260(r0)
    
    beq     r1, r2, @skip
    addi    r5, r0, 1
skip:
    beq     r1, r1, @done
    addi    r5, r0, 2
    
done:
    nop
    iret

.org 256
    addi    r0, r0, 0x1234
