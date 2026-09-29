//=============================================================================
// br.asm -- 6 条条件分支单独测试（beq / bneq / bgt / blt / bge / ble）
//
// 每条分支测**两个方向**，共 12 个检查点，正好占满 r3..r14：
//   * ".T" = 条件成立，**应该跳转**到目标标签；
//   * ".N" = 条件不成立，**应该不跳**、顺序执行下一条。
//
// 观测手段：每条只占 1 个寄存器，用"哨兵值"区分三种结局 ——
//   期望值       -> 正确
//   0x00000BAD   -> 走错分支（该跳没跳 / 不该跳却跳了）
//   0x00000000   -> 整段被跳过（PC 算错，既不进正确路径也不进错误路径）
// 探针式布局（以"应跳"为例）：
//        beq   r1, r2, @T
//        addi  rN, r0, 0x0BAD     <- 没跳：错误证据
//        jal   r0, r0, @T_e       <- 挡住"错误证据顺延进正确路径"
//   @T:  addi  rN, r0, <期望>
//   @T_e:
// "不应跳"把两段对调即可。
//
// 注意：这里用了 `jal r0, r0, @label` 做无条件跳过 —— jal 已经在
//   run_jmp.sh 里单独验证过（9/9）。被测的 6 条分支**不用**来做自己的流程控制，
//   保证不会循环论证。
//
// 操作数（避开符号问题，都用正数）：
//   beq  : 5 == 5 应跳 / 5 == 6 不应跳
//   bneq : 5 != 6 应跳 / 5 == 5 不应跳
//   bgt  : 9 >  5 应跳 / 5 >  9 不应跳
//   blt  : 5 <  9 应跳 / 9 <  5 不应跳
//   bge  : 9 >= 5 应跳 / 5 >= 9 不应跳
//   ble  : 5 <= 9 应跳 / 9 <= 5 不应跳
//
// 期望值表（必须与 br_tb.v 的 expected[] 一致）：
//   r3  beq.T  = 0x0A1     r4  beq.N  = 0x0A2
//   r5  bneq.T = 0x0B1     r6  bneq.N = 0x0B2
//   r7  bgt.T  = 0x0C1     r8  bgt.N  = 0x0C2
//   r9  blt.T  = 0x0D1     r10 blt.N  = 0x0D2
//   r11 bge.T  = 0x0E1     r12 bge.N  = 0x0E2
//   r13 ble.T  = 0x0F1     r14 ble.N  = 0x0F2
//   r15 marker = 0x0AA
//=============================================================================

.org 0x00000000

// ── 1) beq 应跳：5 == 5 ──────────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 5
        beq   r1, r2, @beq_t
        addi  r3, r0, 0x0BAD        // 没跳：错误证据
        jal   r0, r0, @beq_t_e
beq_t:
        addi  r3, r0, 0x0A1         // 应到这里
beq_t_e:

// ── 2) beq 不应跳：5 != 6 ────────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 6
        beq   r1, r2, @beq_n
        addi  r4, r0, 0x0A2         // 应到这里
        jal   r0, r0, @beq_n_e
beq_n:
        addi  r4, r0, 0x0BAD        // 跳了：错误证据
beq_n_e:

// ── 3) bneq 应跳：5 != 6 ─────────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 6
        bneq  r1, r2, @bne_t
        addi  r5, r0, 0x0BAD
        jal   r0, r0, @bne_t_e
bne_t:
        addi  r5, r0, 0x0B1
bne_t_e:

// ── 4) bneq 不应跳：5 == 5 ───────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 5
        bneq  r1, r2, @bne_n
        addi  r6, r0, 0x0B2
        jal   r0, r0, @bne_n_e
bne_n:
        addi  r6, r0, 0x0BAD
bne_n_e:

// ── 5) bgt 应跳：9 > 5 ───────────────────────────────────────────────
        addi  r1, r0, 9
        addi  r2, r0, 5
        bgt   r1, r2, @bgt_t
        addi  r7, r0, 0x0BAD
        jal   r0, r0, @bgt_t_e
bgt_t:
        addi  r7, r0, 0x0C1
bgt_t_e:

// ── 6) bgt 不应跳：5 > 9 不成立 ──────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 9
        bgt   r1, r2, @bgt_n
        addi  r8, r0, 0x0C2
        jal   r0, r0, @bgt_n_e
bgt_n:
        addi  r8, r0, 0x0BAD
bgt_n_e:

// ── 7) blt 应跳：5 < 9 ───────────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 9
        blt   r1, r2, @blt_t
        addi  r9, r0, 0x0BAD
        jal   r0, r0, @blt_t_e
blt_t:
        addi  r9, r0, 0x0D1
blt_t_e:

// ── 8) blt 不应跳：9 < 5 不成立 ──────────────────────────────────────
        addi  r1, r0, 9
        addi  r2, r0, 5
        blt   r1, r2, @blt_n
        addi  r10, r0, 0x0D2
        jal   r0, r0, @blt_n_e
blt_n:
        addi  r10, r0, 0x0BAD
blt_n_e:

// ── 9) bge 应跳：9 >= 5 ──────────────────────────────────────────────
        addi  r1, r0, 9
        addi  r2, r0, 5
        bge   r1, r2, @bge_t
        addi  r11, r0, 0x0BAD
        jal   r0, r0, @bge_t_e
bge_t:
        addi  r11, r0, 0x0E1
bge_t_e:

// ── 10) bge 不应跳：5 >= 9 不成立 ────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 9
        bge   r1, r2, @bge_n
        addi  r12, r0, 0x0E2
        jal   r0, r0, @bge_n_e
bge_n:
        addi  r12, r0, 0x0BAD
bge_n_e:

// ── 11) ble 应跳：5 <= 9 ─────────────────────────────────────────────
        addi  r1, r0, 5
        addi  r2, r0, 9
        ble   r1, r2, @ble_t
        addi  r13, r0, 0x0BAD
        jal   r0, r0, @ble_t_e
ble_t:
        addi  r13, r0, 0x0F1
ble_t_e:

// ── 12) ble 不应跳：9 <= 5 不成立 ────────────────────────────────────
        addi  r1, r0, 9
        addi  r2, r0, 5
        ble   r1, r2, @ble_n
        addi  r14, r0, 0x0F2
        jal   r0, r0, @ble_n_e
ble_n:
        addi  r14, r0, 0x0BAD
ble_n_e:

// ── 收尾 marker ──────────────────────────────────────────────────────
        addi  r15, r0, 0x0AA
