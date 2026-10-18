// mux_macros.h — 双总线架构 (v2 bitmap) 控制信号逻辑表达式宏定义
// 对应 mctrl_signal_bitmap_v2.vh
// A/B 总线 MUX 选择值 (bus_mux 函数编码):
//   0: 0             1: req_rdata     2: iret_addr      3: isr_entry
//   4: pc.pointing   5: 4             6: id.simm32      7: id.uimm32
//   8: rf.rd1        9: rf.rd2       10: au.result
//  11: dtmp[0]      12: dtmp[1]      13: past_pc
//  14: csr_rdata（CSR 读口）
//  15: simm12   （instr[31:20] 独立当作有符号 12 位；通用，不专属 CSR）

// A 总线选择
#define abus_sel_0         ""
#define abus_sel_req_rdata "abus_sel[0]"
#define abus_sel_iret_addr "abus_sel[1]"
#define abus_sel_isr_entry "abus_sel[1] & abus_sel[0]"
#define abus_sel_pc        "abus_sel[2]"
#define abus_sel_4         "abus_sel[2] & abus_sel[0]"
#define abus_sel_simm32    "abus_sel[2] & abus_sel[1]"
#define abus_sel_uimm32    "abus_sel[2] & abus_sel[1] & abus_sel[0]"
#define abus_sel_rd1       "abus_sel[3]"
#define abus_sel_rd2       "abus_sel[3] & abus_sel[0]"
#define abus_sel_alu_res   "abus_sel[3] & abus_sel[1]"
#define abus_sel_dtmp0     "abus_sel[3] & abus_sel[1] & abus_sel[0]"
#define abus_sel_dtmp1     "abus_sel[3] & abus_sel[2]"
#define abus_sel_past_pc "abus_sel[3] & abus_sel[2] & abus_sel[0]"
#define abus_sel_csr       "abus_sel[3] & abus_sel[2] & abus_sel[1]"
#define abus_sel_simm12    "abus_sel[3] & abus_sel[2] & abus_sel[1] & abus_sel[0]"
// B 总线选择
#define bbus_sel_0         ""
#define bbus_sel_req_rdata "bbus_sel[0]"
#define bbus_sel_iret_addr "bbus_sel[1]"
#define bbus_sel_isr_entry "bbus_sel[1] & bbus_sel[0]"
#define bbus_sel_pc        "bbus_sel[2]"
#define bbus_sel_4         "bbus_sel[2] & bbus_sel[0]"
#define bbus_sel_simm32    "bbus_sel[2] & bbus_sel[1]"
#define bbus_sel_uimm32    "bbus_sel[2] & bbus_sel[1] & bbus_sel[0]"
#define bbus_sel_rd1       "bbus_sel[3]"
#define bbus_sel_rd2       "bbus_sel[3] & bbus_sel[0]"
#define bbus_sel_alu_res   "bbus_sel[3] & bbus_sel[1]"
#define bbus_sel_dtmp0     "bbus_sel[3] & bbus_sel[1] & bbus_sel[0]"
#define bbus_sel_dtmp1     "bbus_sel[3] & bbus_sel[2]"
#define bbus_sel_csr       "bbus_sel[3] & bbus_sel[2] & bbus_sel[1]"
#define bbus_sel_simm12    "bbus_sel[3] & bbus_sel[2] & bbus_sel[1] & bbus_sel[0]"
#define bbus_sel_past_pc "bbus_sel[3] & bbus_sel[2] & bbus_sel[0]"
// ALU 操作 (au.operate[4:0], bits 12:8)
//   低 4 bit 是老编码；bit4 来自控制字 bit12（2026-10 回收的空位）。
//   ⚠ alu_op_rol/ror/shl/shr 是**过期别名**（值分别等于 7/8/9/10，
//     与 ALU 实际语义不符），不要在新微码里使用。
#define alu_op_nop   ""
#define alu_op_add   "au.operate[0]"
#define alu_op_sub   "au.operate[1]"
#define alu_op_and   "au.operate[1] & au.operate[0]"
#define alu_op_or    "au.operate[2]"
#define alu_op_xor   "au.operate[2] & au.operate[0]"
#define alu_op_nor   "au.operate[2] & au.operate[1]"
#define alu_op_rol   "au.operate[2] & au.operate[1] & au.operate[0]"
#define alu_op_ror   "au.operate[3]"
#define alu_op_shl   "au.operate[3] & au.operate[0]"
#define alu_op_shr   "au.operate[3] & au.operate[1]"
#define alu_op_gshl  "au.operate[2] & au.operate[1] & au.operate[0]"   // 与旧版 rol 相同，占用
#define alu_op_grol  "au.operate[3]"                                    // 与旧版 ror 相同，占用
#define alu_op_cmp   "au.operate[3] & au.operate[0]"
#define alu_op_cmpu  "au.operate[3] & au.operate[1]"
#define alu_op_mulul "au.operate[3] & au.operate[2]"
#define alu_op_muluh "au.operate[3] & au.operate[2] & au.operate[0]"
#define alu_op_divu  "au.operate[3] & au.operate[2] & au.operate[1]"
#define alu_op_remu  "au.operate[3] & au.operate[2] & au.operate[1] & au.operate[0]"
// 2026-10 新增（需要 5 bit / 控制字 bit12；目前还没有指令用它们，
// 等 lb/lh/lbu/lhu/srai 的指令定下来后再加到 mcode_srcs）
#define alu_op_sra   "au.operate[3] & au.operate[1] & au.operate[0]"        // 11=01011
#define alu_op_sext8 "au.operate[4]"                                        // 16=10000
#define alu_op_sext16 "au.operate[4] & au.operate[0]"                       // 17=10001

// 立即数使用位域 (imm_use_field, bit 24)
#define imm_use_rs2 ""
#define imm_use_rdr "imm_use_field"

// pc_branch_en (bit 13)
//  bit 12 现在给 au.operate[4]，见 rtl-design/mctrl_signal_bitmap_v2.vh。
#define pc_branch_en "pc_branch_en"

// pc_branch_type[2:0] (bits 16:14)
#define pc_branch_j    ""
#define pc_branch_beq  "pc_branch_type[0]"
#define pc_branch_bne  "pc_branch_type[1]"
#define pc_branch_bgt  "pc_branch_type[1] & pc_branch_type[0]"
#define pc_branch_blt  "pc_branch_type[2]"
#define pc_branch_bz   "pc_branch_type[2] & pc_branch_type[0]"
#define pc_branch_bgez "pc_branch_type[2] & pc_branch_type[1]"
#define pc_branch_blez "pc_branch_type[2] & pc_branch_type[1] & pc_branch_type[0]"
#define pc_branch_bge  "pc_branch_type[2] & pc_branch_type[1]"
#define pc_branch_ble  "pc_branch_type[2] & pc_branch_type[1] & pc_branch_type[0]"

// 内存接口
#define req_byen_byte  "req_byte_en[0]"
#define req_byen_word  "req_byte_en[1] & req_byte_en[0]"
#define req_byen_dword "req_byte_en[3] & req_byte_en[2] & req_byte_en[1] & req_byte_en[0]"

#define mem_load  ""
#define mem_store "req_we"

// 微码控制器
#define mc_wait_none     ""
#define mc_wait_req_ready "mc_wait_signum[0]"
#define mc_wait_req_done  "mc_wait_signum[1]"
#define mc_wait_alu_done  "mc_wait_signum[1] & mc_wait_signum[0]"
#define mc_wait_stop      "mc_wait_signum[2] & mc_wait_signum[1] & mc_wait_signum[0]"

#define mc_op_sel_rst ""
#define mc_op_sel_id  "mctl_nrst"

// CSR 写使能（bit 31）：1 = 写，0 = 读。读是靠把总线选到 `abus_sel_csr`。
#define csr_we "csr_we"

//#define dtmp_sel_0 ""
//#define dtmp_sel_1 "dtmp_idx"
