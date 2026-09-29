#include "multi_beat_macros.h"
#include "mux_macros.h"

// 指令体前缀 — I型：rd1 + simm32 → rd
#define i_exec "`abus_sel_rd1` & `bbus_sel_simm32` & rf_we & `imm_use_rs2`"
// 指令体前缀 — R型：rd1 + rd2 → rd
#define r_exec "`abus_sel_rd1` & `bbus_sel_rd2` & rf_we"

// 指令收尾：PC+=4 + 控制器复位回 IF
#define end_instruct "`alu_op_add` & `abus_sel_pc` & `bbus_sel_4` & `mc_wait_none` & `pc_branch_j` & pc_branch_en" 

// 占位终止字：一个"什么都不做"、但必须**非零**且**不带 mctl_nrst** 的字。
//   * 不带 mctl_nrst：控制器据此把 mpc 归零回 IF（见 mcode_ctrl_v2 的
//     `if(rst || !nrst) mpc <= 0`，!nrst 优先级最高）。
//   * 必须非零：全 0 的字在微码源码里没法表达（会被 preprocessor/mapper 当空行丢掉）。
//   * 借 alu_op_add（bit8=1）占位：它不设 rf_we，也不会动 PC/总线，写不坏东西。
// 用途：pc+4 已并入取指公操作后，多拍指令（乘除 / sw / sb）在"等待字"
//      等完最后一拍，用这个字收尾，取代原来的 end_instruct。
#define do_nothing "`alu_op_add`"

// 分支/跳转组合宏
#define preset_fallthrough "mctl_nrst & `alu_op_add` & `abus_sel_pc` & `bbus_sel_4` & pc_fw_en & pc_branch_en & `pc_branch_j`"
#define branch_cmp "`alu_op_nop` & `abus_sel_rd1` & `bbus_sel_rd2` & pc_branch_en"
#define calc_pc_rel_offset "`alu_op_add` & `abus_sel_pc` & `bbus_sel_simm32` & dtmp_we"

// 数据操作
#define calc_data_offset "`alu_op_add` & `abus_sel_rd1` & `bbus_sel_simm32` & dtmp_we"
#define calc_data_offset_rdr "`calc_data_offset` & `imm_use_rdr`"
#define calc_data_offset_rs2 "`calc_data_offset` & `imm_use_rs2`"
