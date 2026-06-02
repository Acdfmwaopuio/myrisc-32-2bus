双总线微码迁移状态 — 2026-06-02 15:45
=======================================

已改写（✅ 直接可用）

tools/mcode_processor/mcode_srcs/
  ✅ 01-addi   — 组合逻辑 I 型
  ✅ 02-shli   — 组合逻辑 I 型
  ✅ 03-roli   — 组合逻辑 I 型
  ✅ 04-subi   — 组合逻辑 I 型
  ✅ 05-lui    — 特殊（abus_sel_uimm32）
  ✅ 06-muliu  — 时序 I 型乘
  ✅ 07-diviu  — 时序 I 型除
  ✅ 08-remiu  — 时序 I 型余
  ✅ 11-add    — 组合逻辑 R 型
  ✅ 12-cmp    — 组合逻辑 R 型
  ✅ 13-and    — 组合逻辑 R 型
  ✅ 14-or     — 组合逻辑 R 型
  ✅ 15-shl    — 组合逻辑 R 型
  ✅ 16-rol    — 组合逻辑 R 型
  ✅ 17-sub    — 组合逻辑 R 型
  ✅ 18-xor    — 组合逻辑 R 型
  ✅ 1A-cmpu   — 组合逻辑 R 型
  ✅ 1B-mulu   — 时序 R 型乘
  ✅ 1C-divu   — 时序 R 型除
  ✅ 1D-remu   — 时序 R 型余
  ✅ 1F-not    — 组合逻辑 R 型
  ✅ 20-jalr   — I 型跳转（写 PC + 写 rd）
  ✅ 2F-jal    — I 型跳转（写 PC + 写 rd）
  ✅ 21-beq    — SW 型条件分支
  ✅ 32-lb     — I 型加载字节（mc_wait_req_done）
  ✅ 42-sb     — SW 型存字节（mc_wait_req_done）
  ✅ 22-bneq   — SW 型条件分支（共用 beq 模式）
  ✅ 23-bgt    — SW 型条件分支
  ✅ 24-blt    — SW 型条件分支
  ✅ 25-bge    — SW 型条件分支
  ✅ 26-ble    — SW 型条件分支
  ✅ 31-lw     — I 型加载字（mc_wait_req_done）
  ✅ 41-sw     — SW 型存字（mc_wait_req_done）

未改写（需自行迁移）

📁 其他
  ⬜ 50-iret               — 中断返回
  ⬜ 00-0-interrupted-ifetch  — 中断陷入

设计变更

  - `fw_en` 输入端口已从 `pcptr.v` 移除（对应回答早期问题：不需要了）
  - PC 推进由 ALU 计算 `abus=pc + bbus=4` → `alu_res`，通过 `branch_offset` 写入 pcptr
  - `branch_offset` 在正常周期携带 ALU 结果（PC+4），分支时携带 `dtmp0`（分支目标）
  - `branch_sign && branch_en` 作为统一的 PC 写使能

可用的新宏 (mux_macros.h)

  `i_exec`      mctl_nrst + abus=rd1 + bbus=simm32 + rf_we + imm_use_rs2
  `r_exec`      mctl_nrst + abus=rd1 + bbus=rd2 + rf_we
  `end_instruct` alu_op_add + abus=pc + bbus=4 + pc_fw_en + no_wait

未改文件仍用旧信号名（alup2_sel_*, rf_wd_sel_*, pc_din_sel_*, mem_using_stat*），
需手动替换为 abus_sel_* / bbus_sel_* / pc_fw_en / pc_branch_* 等。
