// Verilog hex 输出测试
.org 0x1000

reset:
    addi r1, r0, 1
    addi r2, r0, 2
    add  r3, r1, r2
    beq  r1, r2, @skip
    nop
skip:
    sw   r1, r3, 100
    lw   r4, r1, 200
    jalr r0, r0, @reset
