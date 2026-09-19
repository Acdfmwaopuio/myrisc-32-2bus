.org 0x00
main:
    beq r0, r0, @subr

.org 0x1234
subr:
    lw r2, 0x1919(r1)
    sw r2, 0x1145(r3)
