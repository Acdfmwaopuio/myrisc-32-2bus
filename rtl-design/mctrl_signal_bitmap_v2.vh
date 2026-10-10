wire [data_digits - 1:0] mctrl_signal    = mc_ctrl_signal;

// 总线选择 
assign                   abus_sel        = mctrl_signal[3:0];
assign                   bbus_sel        = mctrl_signal[7:4];

// ALU 控制 
assign                   alu_operate     = mctrl_signal[11:8];

// 分支控制 
wire                     pc_fw_en        = mctrl_signal[12];
wire                     pc_branch_en    = mctrl_signal[13];
wire [2:0]               pc_branch_type  = mctrl_signal[16:14];

// 存储器接口 
assign                   req_valid       = mctrl_signal[17];
assign                   req_we          = mctrl_signal[18];
assign                   req_byte_en     = mctrl_signal[22:19];

// 寄存器写回 
wire                     rf_we           = mctrl_signal[23];
wire		         imm_use_field   = mctrl_signal[24];

// 指令寄存器 
wire                     ir_we           = mctrl_signal[25];

// 微码控制器
wire			 mctl_nrst       = mctrl_signal[26];
wire [2:0]		 mc_wait_signum  = mctrl_signal[29:27];

//暂存寄存器
wire                     dtmp_we         = mctrl_signal[30];

//上下文（寄存器组）切换 —— swctx 专用。本体是 cpu_2bus_ver.v 的 ctx_r，
//   地址高位在 regf.v（见那边「上下文维度」）。
wire                     ctx_we          = mctrl_signal[31];
