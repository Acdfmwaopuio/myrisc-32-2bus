wire [data_digits - 1:0] mctrl_signal    = mc_ctrl_signal;

// 总线选择 
assign                   abus_sel        = mctrl_signal[3:0];
assign                   bbus_sel        = mctrl_signal[7:4];

// ALU 控制（4 bit；2026-10 曾短暂扩成 5 bit，2026-10-18 又收回 4 bit）
assign                   alu_operate     = mctrl_signal[11:8];

// 分支控制 
//  bit 12 现在**空着**。履历：旧 pc_fw_en（2026-10-11 删）→ 2026-10 回收成
//  `alu_operate[4]`（为了 sext8/sext16 的 16/17 码）→ 2026-10-18 ALU 收回
//  4 bit（腾码方式见 alu.v 头注释），bit12 重新空出，留给以后的功能。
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

//CSR 访问（控制字 bit 31）：**1 = 写，0 = 读**。
//  读那一侧不是由这一位选通的 —— 读就是把总线 mux 选到 14 号源
//  （`abus_sel_csr`，见 cpu_2bus_ver.v 的 csr_rdata / bus[14]）。
//  所以"读 CSR"的控制字里 csr_we = 0、abus_sel = 14；"写 CSR"才置这一位。
//  被写的 CSR 号由 data_temp[0] 给出（csrr/csrrw 的第一个微码字算出来的
//  `R[rs2] + sext12(offset)`），写数据走 B 总线。
wire                     csr_we          = mctrl_signal[31];
