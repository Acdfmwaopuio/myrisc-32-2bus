wire [data_digits - 1:0] mctrl_signal    =
			 // tools/mcode_processor/output/
			 // 00-0-interrupted-ifetch.hex
			 interrupt_pending ? 32'h20000017 : 
			 mc.ctrl_signal;

//pc输入选择
wire [1:0]               pc_din_sel      = mctrl_signal[1:0];
//pc跳转方式：绝对还是相对
assign                   pc.abs_addr     = mctrl_signal[2];
//立即数使用位域
wire		         imm_use_field   = mctrl_signal[3];
//允许pc进行跳转
wire			 pc_branch_en    = mctrl_signal[4];
//分支类型
wire [2:0]		 pc_branch_type  = mctrl_signal[7:5];
//选择寄存器堆写数据来源
wire [1:0]		 rf_wd_src_sw    = mctrl_signal[9:8];
//微程序控制器复位(为0时)，防止卡死在不存在的指令
wire			 mctl_nrst       = mctrl_signal[10];
//alu第二参数来源
wire			 alup2_sel       = mctrl_signal[11];
//内存使用状态
wire [1:0]		 mem_using_stat  = mctrl_signal[13:12];
//内存请求有效
wire			 bus_req         = mctrl_signal[14]; //片内设备
assign                   req_valid       = bus_req; //片外设备
//内存写字节使能
assign                   req_byte_en     = mctrl_signal[18:15];

wire                     rf_we           = mctrl_signal[19];

assign                   au.operate      = mctrl_signal[23:20];

wire [2:0]		 mc_wait_signum  = mctrl_signal[26:24];
//1:id.opcode 0: 0
wire	                 mc_op_nrst      = mctrl_signal[27];

assign		         req_we          = mctrl_signal[28];

assign                   pc.fw_en        = mctrl_signal[29];

wire                     ir_rst          = mctrl_signal[30];

wire                     ir_we           = mctrl_signal[31];
