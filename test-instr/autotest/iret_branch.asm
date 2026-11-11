//=============================================================================
// iret_branch.asm -- 【iret 返回地址：分支生效后立即被中断】（配合 iret_branch_tb.v）
//
// 被测对象：
//   cpu_2bus_ver.v 里 iret_addr 的采样条件：
//       if(!interrupt_pending && !isr_running) iret_addr <= pc_pointing;
//   iret_addr 是 pc_pointing 的"连续影子"，而它与 pcptr 的 data 在**同一个
//   posedge** 上更新 —— 所以它恒定**滞后 PC 一拍**。
//
// 什么情况下这滞后会咬人：
//   中断只在 mpc==0（取指公操作的 step 0）被接受，那是**指令边界**。
//   pcptr 只在"跳转生效"那一拍改写 PC，而分支/跳转的 PC 写入微指令恰好是
//   该指令的**最后一条微指令** —— 也就是说，mpc 紧接着就回到 0。
//   于是"分支之后立刻被中断"时，接受中断那一拍的 pc_pointing 已经变成跳转
//   目标，而 iret_addr 里留着的还是**上一拍的旧值 = fall-through 地址**。
//   结果：iret 返回到分支的 fall-through，分支等于没发生。
//
// 为什么用 `beq r0,r0,@self` 自循环来复现（而不是外部调时序）：
//   自循环体只有一条指令，所以**每一个**指令边界的前一条微指令都是这条分支，
//   也就是 PC 刚被改写的那一拍。
//     -> 中断无论落在循环里的哪个周期，接受边界都必然紧跟在这条分支之后，
//        必然踩中那个窗口。不需要把 exti 的注入时刻和 CPU 周期对齐调参，
//        复现是确定性的。
//
// 观测：
//   * 直接量：ISR 期间读 soc.cu.iret_addr（此时已冻结）
//       期望 = 0x200（分支自身的地址，因为目标就是自身）
//       bug  = 0x204（fall-through）—— iret_addr 滞后一拍取到的旧值
//   * 行为量：mem[0x3F8] 是 fall-through 侧才有的证据字
//       返回地址正确 -> 永远不执行 0x204，mem[0x3F8] 保持 0
//       返回地址错   -> 执行 0x204 的 `sw`，mem[0x3F8] = 0x0BAD
//
// 证据值取 0x0BAD 而不是 0xDEAD 是有意的：`li` 的 16 位立即数会**符号扩展**，
//   0xDEAD 的 bit15 = 1，存进去会变成 0xFFFFDEAD。这里要一个一眼能认的正数。
//
// 寄存器分工：
//   r8  = 0x0BAD  fall-through 证据值（ISR 不许碰它）
//   r9  = 0xFFFF_F000  intr_ctrl 基址
//   r11, r12  ISR 内部临时用
//
// 数据地址：
//   0x3F8  fall-through 证据字
//
// 期望值（必须与 iret_branch_tb.v 一致）：
//   check1 isr-entered  pc 到达过 0x300（中断确实进来了）
//   check2 iret-addr    iret_addr == 0x200（不是 0x204）
//   check3 no-fallthru  mem[0x3F8] != 0x0BAD（fall-through 没被执行）
//   check4 isr-cleared  isr_running 回到 0（iret 正常退出，之后还能再中断）
//=============================================================================

.org 0x00000000

// ── 配置中断控制器：exti[0] = INT0 = irq2 -> ISR @0x300 ────────────
//    ⚠ 2026-11 起 exti[0] 不再与定时器线或（irq_map.v 一位一个源）：
//       exti[0]=INT0=2、exti[1]=INT1=3，irq0 现在是 T0。
        li    r9, -0x1000           // r9 = 0xFFFF_F000
        li    r1, 0x300
        sw    r1, 0x28(r9)          // isr_addr[2] = 0x300（INT0 -> ISR）
        li    r1, 1
        sw    r1, 0x00(r9)          // isr_global_en = 1
        li    r1, 4
        sw    r1, 0x04(r9)          // isr_en = bit2（只开 irq2）
        sw    r0, 0x08(r9)          // isr_trig_type = 0（电平触发）

        li    r8, 0x0BAD            // fall-through 证据值（正数，避开 li 的符号扩展）

// ── 跳到自循环。用显式跳转跨过中间空白，不依赖"未定义编码回落到取指"的行为 ──
        jal   r0, r0, @self

// ── 被测点 @0x200：无限自循环 ───────────────────────────────────────
//    每个指令边界(mpc==0)的前一条微指令都是 0x200 这条 beq。
.org 0x00000200
self:
        beq   r0, r0, @self         // 0x200  恒真，跳到自身
        sw    r8, 0x3F8(r0)         // 0x204  fall-through：返回地址错时才会执行
        beq   r0, r0, @trap         // 0x208
trap:
        beq   r0, r0, @trap         // 0x20C  停在 fall-through 一侧

// ── ISR @0x300：关中断 + 清挂起 + iret，不碰 r8 ─────────────────────
.org 0x00000300
isr0:
        li    r11, -0x1000
        sw    r0, 0x04(r11)         // isr_en = 0（挡新脉冲）
        li    r12, 4
        sw    r12, 0x0c(r11)        // 清 irq2 挂起位
        iret
