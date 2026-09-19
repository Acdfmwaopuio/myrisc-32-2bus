.org 0x80000000
main:
    addi r1, r0, 1

.org 0xC0001000
data:
    lw r2, 0x1234(r0)
