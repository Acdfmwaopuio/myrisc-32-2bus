.org 0x00
main:
    addi r1, r0, 0x0001       // 立即数
    addi r2, r0, data         // label 字面量（绝对地址）
    addi r3, r0, @target      // @label（相对 PC 偏移）
    
    beq r1, r0, @skip         // beq 必须用 @label（相对跳转）
    
.org 0x10
data:
    .word 0x1234
    
.org 0x18
target:
    lw r4, r0, data           // lw label 字面量
    lw r5, r0, @data          // lw @label（相对 PC）
    sw r1, r0, data           // sw label 字面量
    sw r2, r0, @data          // sw @label（相对 PC）

.org 0x30
skip:
    add r6, r4, r5

.org 0x40
end:
    beq r0, r0, @skip
