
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
