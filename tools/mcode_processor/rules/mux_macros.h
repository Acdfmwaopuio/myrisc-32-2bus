// mux_macros.txt - MUX 控制信号逻辑表达式宏定义
#define imm_use_rs2 ""
#define imm_use_rdr "imm_use_field"

#define pc_branch_j ""
#define pc_branch_beq "pc_branch_type[0]"
#define pc_branch_bne "pc_branch_type[1]"
#define pc_branch_bgt "pc_branch_type[1] & pc_branch_type[0]"
#define pc_branch_blt "pc_branch_type[2]"
#define pc_branch_bz "pc_branch_type[2] & pc_branch_type[0]"
#define pc_branch_bgez "pc_branch_type[2] & pc_branch_type[1]"
#define pc_branch_blez "pc_branch_type[2] & pc_branch_type[1] & pc_branch_type[0]"
#define pc_branch_bge "pc_branch_type[2] & pc_branch_type[1]"
#define pc_branch_ble "pc_branch_type[2] & pc_branch_type[1] & pc_branch_type[0]"

#define pc_din_sel_simm32 ""
#define pc_din_sel_rd1 "pc_din_sel[0]"
#define pc_din_sel_iret "pc_din_sel[1]"
#define pc_din_sel_isr "pc_din_sel[0] & pc_din_sel[1]"

#define rf_wd_sel_nop ""
#define rf_wd_sel_alu "rf_wd_src_sw[0]"
#define rf_wd_sel_pc "rf_wd_src_sw[1]"
#define rf_wd_sel_rdmem "rf_wd_src_sw[0] & rf_wd_src_sw[1]"

#define mem_ustat_nop ""
#define mem_ustat_if "mem_using_stat[0]"
#define mem_ustat_load "mem_using_stat[1]"
#define mem_ustat_store "mem_using_stat[1] & mem_using_stat[0]"

#define req_rd ""
#define req_byen_byte "req_byte_en[0]"
#define req_byen_word "req_byte_en[1] & req_byte_en[0]"
#define req_byen_dword "req_byte_en[3] & req_byte_en[2] & req_byte_en[1] & req_byte_en[0]"

#define alup2_sel_rd2 ""
#define alup2_sel_sximm16 "alup2_sel"

#define alu_op_nop ""
#define alu_op_add "alu_op[0]"
#define alu_op_sub "alu_op[1]"
#define alu_op_and "alu_op[1] & alu_op[0]"
#define alu_op_or "alu_op[2]"
#define alu_op_xor "alu_op[2] & alu_op[0]"
#define alu_op_not "alu_op[2] & alu_op[1]"
#define alu_op_rol "alu_op[2] & alu_op[1] & alu_op[0]"
#define alu_op_ror "alu_op[3]"
#define alu_op_gshl "alu_op[2] & alu_op[1] & alu_op[0]"
#define alu_op_grol "alu_op[3]"
#define alu_op_cmp "alu_op[3] & alu_op[0]"
#define alu_op_cmpu "alu_op[3] & alu_op[1]"


#define mc_wait_none ""
#define mc_wait_req_ready "mc_wait_signum[0]"
#define mc_wait_req_done "mc_wait_signum[1]"
#define mc_wait_alu_done "mc_wait_signum[1] & mc_wait_signum[0]"
#define mc_wait_stop "mc_wait_signum[2] & mc_wait_signum[1] & mc_wait_signum[0]"

#define mc_op_sel_rst ""
#define mc_op_sel_id "mc_op_nrst"

#define mem_load ""
#define mem_store "req_we"
