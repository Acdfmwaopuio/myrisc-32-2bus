
.org 0x00000000
        addi  r1, r0, 0x100          // r1 = jalr 的目标地址 0x100
        jal   r5, r0, @jal_land      // [jal]  r5 = 返回地址(0x008)，PC -> 0x020
        addi  r6, r0, 0x0A1          // [jal 返回点]
        jalr  r9, r1, 0              // [jalr] r9 = 返回地址(0x010)，PC -> r1
        addi  r10, r0, 0x0A2         // [jalr 返回点]
        addi  r15, r0, 0x0AA         // marker：两条都跑完了

.org 0x00000020
jal_land:
        addi  r11, r0, 0x0B1         // [jal 目标]
        jalr  r0, r5, 0              // 用 r5 里的链接地址返回 0x008
        addi  r12, r0, 0x0BAD        // 陷阱：没回到 0x008 就会落到这里

.org 0x00000100
jalr_land:
        addi  r14, r0, 0x0B2         // [jalr 目标]
        jalr  r0, r9, 0              // 用 r9 里的链接地址返回 0x010
        addi  r8, r0, 0x0BAD         // 陷阱：没回到 0x010 就会落到这里
