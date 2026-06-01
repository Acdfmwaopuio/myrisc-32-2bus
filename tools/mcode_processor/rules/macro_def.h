#include "multi_beat_macros.h"
#include "mux_macros.h"

// 指令体前缀 — I型：rd1 + simm32 → rd
#define i_exec "mctl_nrst & `abus_sel_rd1` & `bbus_sel_simm32` & rf_we & `imm_use_rs2`"
// 指令体前缀 — R型：rd1 + rd2 → rd
#define r_exec "mctl_nrst & `abus_sel_rd1` & `bbus_sel_rd2` & rf_we"

// 指令收尾：PC+=4 + 控制器复位回 IF
#define end_instruct "`alu_op_add` & `abus_sel_pc` & `bbus_sel_4` & pc_fw_en & `mc_wait_none` & `pc_branch_j` & pc_branch_en" 
