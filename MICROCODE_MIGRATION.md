双总线微码迁移状态 — 2026-06-01 11:49
=======================================

已改写（✅ 直接可用）

tools/mcode_processor/mcode_srcs/
  ✅ 01-addi   — 组合逻辑 I 型
  ✅ 02-shli   — 组合逻辑 I 型
  ✅ 03-roli   — 组合逻辑 I 型
  ✅ 04-subi   — 组合逻辑 I 型
  ✅ 05-lui    — 特殊（abus_sel_uimm32）
  ✅ 11-add    — 组合逻辑 R 型
  ✅ 12-cmp    — 组合逻辑 R 型
  ✅ 13-and    — 组合逻辑 R 型
  ✅ 14-or     — 组合逻辑 R 型
  ✅ 15-shl    — 组合逻辑 R 型
  ✅ 16-rol    — 组合逻辑 R 型
  ✅ 17-sub    — 组合逻辑 R 型
  ✅ 18-xor    — 组合逻辑 R 型
  ✅ 1A-cmpu   — 组合逻辑 R 型
  ✅ 1F-not    — 组合逻辑 R 型

未改写（需自行迁移）

📁 乘除（时序，有 mc_wait_alu_done）
  ⬜ 06-muliu  — I 型乘
  ⬜ 07-diviu  — I 型除
  ⬜ 08-remiu  — I 型余
  ⬜ 1B-mulu   — R 型乘
  ⬜ 1C-divu   — R 型除
  ⬜ 1D-remu   — R 型余

📁 跳转（写 PC + 写 rd）
  ⬜ 20-jalr   — I 型跳转
  ⬜ 2F-jal    — I 型跳转

📁 分支（条件 PC 变更）
  ⬜ 21-beq    — SW 型
  ⬜ 22-bneq
  ⬜ 23-bgt
  ⬜ 24-blt
  ⬜ 25-bge
  ⬜ 26-ble

📁 加载/存储（内存访问，有 mc_wait_req_done）
  ⬜ 31-lw     — I 型加载字
  ⬜ 32-lb     — I 型加载字节
  ⬜ 41-sw     — SW 型存字
  ⬜ 42-sb     — SW 型存字节

📁 其他
  ⬜ 50-iret               — 中断返回
  ⬜ 00-0-interrupted-ifetch  — 中断陷入

可用的新宏 (mux_macros.h)

  `i_exec`      mctl_nrst + abus=rd1 + bbus=simm32 + rf_we + imm_use_rs2
  `r_exec`      mctl_nrst + abus=rd1 + bbus=rd2 + rf_we
  `end_instruct` alu_op_add + abus=pc + bbus=4 + pc_fw_en + no_wait

未改文件仍用旧信号名（alup2_sel_*, rf_wd_sel_*, pc_din_sel_*, mem_using_stat*），
需手动替换为 abus_sel_* / bbus_sel_* / pc_fw_en / pc_branch_* 等。
