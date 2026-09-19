// Verilog hex 输出测试
.org 0x1000

reset:
    addi r1, r0, 1
    addi r2, r0, 2
    add  r3, r1, r2
    beq  r1, r2, @skip
    nop
skip:
    sw   r3, 100(r1)
    lw   r4, 200(r1)
    jalr r0, r0, @reset
