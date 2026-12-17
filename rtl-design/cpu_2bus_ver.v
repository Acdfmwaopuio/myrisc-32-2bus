module cpu #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			    clk,rst,

     input			    intr,
     input [data_digits - 1:0]	    isr_entry,	  // 中断入口

     //中断返回地址：寄存器本体在 intr_ctrl（见 intr_ctrl.v 文件头「iret_addr 的归属」）
     input [data_digits - 1:0]	    iret_addr_in, // 由 intr_ctrl 持有并回送（iret 微码 + 调试口读它）
     output wire [data_digits - 1:0] cpu_pc,	  // 取指地址，**组合直通**给 intr_ctrl
     output wire		    iret_capture, // 中断被接受那一拍（**组合**，不能打拍）
     output wire		    iret_restore, // iret 执行那一拍（**组合**，给 intr_ctrl 恢复中断使能）

    //handshake总线(自制),其中clk rst共用cpu本体的
    //对外接口
     input wire			    req_done,	  //外部请求传输完成脉冲
				    req_ready, //外部总线设备就绪
     input wire [data_digits - 1:0] req_rdata_in, //读数据
    //输出信号内外复用
     output wire		    req_we,	  // 写使能，低电平为读取
     output [data_digits - 1:0]	    req_addr,	  // 请求地址
     output [data_digits - 1:0]	    req_wdata,	  // 写数据
     output wire		    req_valid,	  // 请求有效
     output wire [data_bytes - 1:0] req_byte_en,  // 字节使能

     input			    ce,		  // 时钟使能：0 = 冻结
     input [7:0]		    dbg_idx,	  // 状态索引（见 dbg_val 的 case）
     output reg [data_digits - 1:0] dbg_val,	  // 状态值
     input			    dbg_rf_we,	  // 写通用寄存器
     input [3:0]		    dbg_rf_wa,
     input [data_digits - 1:0]	    dbg_rf_wd,
     input			    dbg_pc_we,	  // 写 PC
     input [data_digits - 1:0]	    dbg_pc_val,
     input			    dbg_mcrst,	  // 复位微码时序
     // DM 正在**读**寄存器堆：把 regf 端口 A 的地址让给 dbg_idx。
     // 端口 A 是 rd1 与写口共用的那一个（BSRAM 只有两个物理读口）。
     // 注意这不等于"停机"—— RREG 允许在 CPU 跑着的时候发（doc §3.4）。
     input			    dbg_sel,

     input			    dbg_csr_re,
     input			    dbg_csr_we,
     input [data_digits - 1:0]	    dbg_csr_wd,

     input			    dbg_con_ready, // DM：上一个字符已被主机取走（1 = 可以写）
     output wire		    dbg_csr_iwe,   // 指令侧 CSR 写（= csr_we，电平）
     output wire [11:0]		    dbg_csr_iidx,  // 指令侧 CSR 号（= csr_sel）
     output wire [7:0]		    dbg_csr_iwd,   // 指令侧写数据低 8 位（= csr_d[7:0]）

     output [11:0]		    dbg_mpc,	  // 给 DM 的断点比较器
     output			    dbg_cpu_req_valid,
     output			    dbg_cpu_req_we,
     output [data_digits - 1:0]	    dbg_cpu_req_addr,
     output [data_digits - 1:0]	    dbg_past_pc
     );
   wire is_ifetch;
   
   // 注意：为了防止发生时钟竞争，在设计带有寄存器的组件时候应该注意：
   // 状态更新和数据更新应该分别发生于时钟的上升和下降沿

   wire [31:0] abus, bbus, alu_res_comb;
   wire [3:0]  abus_sel, bbus_sel;
   reg [31:0]  alu_res;
   
   // 子模块内部信号的显式声明，替代原有的层次引用(mc.step、au.done 等)
   wire [7:0]  mc_opcode;
   wire [11:0] mc_mpc;
   wire [31:0] mc_ctrl_signal;
   wire [31:0] pc_pointing;
   wire        alu_done;
   wire [3:0]  alu_operate;   // 2026-10-18 收回 4 bit（见 alu.v / bitmap 注释）
   wire        alu_RZF, alu_PQF, alu_GTF, alu_LTF, alu_GQF, alu_LQF;
   wire [31:0] ir_instruct_out;
   wire [7:0]  id_opcode;
   wire [3:0]  id_rdr, id_rs1, id_rs2;
   wire [31:0] id_simm32, id_uimm32;
   wire [31:0] rf_rd1, rf_rd2, rf_regV;
      
   reg [data_digits - 1:0] req_rdata;

   // 取指预取（2026-11，见 rtl-design/instr_prefetch.v）
   //   这三个是"微码侧"看到的东西：缓冲状态 / 缓冲里的字 / 本主机事务完成。
   //   提前声明是因为 mc_wait_signals 和 instr_reg 在下文先用到它们。
   wire        pref_valid;      // 指令缓冲有字
   wire [31:0] pref_data;       // 指令缓冲里的字（写 IR 的数据源）
   wire        cpu_done;        // 本主机的事务完成（仲裁器已按归属门控）

   reg	      isr_running;
      
 wire interrupt_pending = //取指令时进行中断检测
      mc_mpc == 0 && intr && !isr_running;
   
   assign iret_capture = interrupt_pending & ce;
   
   localparam opcode_iret = 8'h50;
   
   wire iret_pending = mc_opcode == opcode_iret && 
	mc_mpc == 0;

   assign iret_restore = iret_pending & ce;
   
   always@(posedge clk)
     if(rst)
       isr_running <= 1'b0;
     else if (ce) begin
       if(iret_pending)
	 isr_running <= 1'b0;
       else if(interrupt_pending)
	 isr_running <= 1'b1;
     end
   
   //IF-DE-EX-MA-WB
   
   //微码控制信号定义文件
`include "mctrl_signal_bitmap_v2.vh"

   // 读数据按**微码字节使能**掩码（这个窗口语义由设备侧的适配器保证）。
   //   ⚠ 用的是 mctrl_req_byte_en（微码的意图），不是模块输出的 req_byte_en ——
   //     后者现在是仲裁后的总线信号，取指事务期间它是 4'hF，与本笔 load 无关。
   always@(*)begin
      req_rdata[7:0]   = mctrl_req_byte_en[0] ? req_rdata_in[7:0]   : 0;
      req_rdata[15:8]  = mctrl_req_byte_en[1] ? req_rdata_in[15:8]  : 0;
      req_rdata[23:16] = mctrl_req_byte_en[2] ? req_rdata_in[23:16] : 0;
      req_rdata[31:24] = mctrl_req_byte_en[3] ? req_rdata_in[31:24] : 0;
   end

   // 取指公操作的字序（与 mcode_srcs/00-0-ifetch-public-operate-nop 一致）：
   //   mpc0 等缓冲 + 写 IR / mpc1 pc+=4
   localparam [11:0] IF_LAST_MPC = 12'd1;   // 最后一字：pc+=4，也是调试停机点

   wire [7:0] mc_din = (mc_mpc == IF_LAST_MPC) ? pref_data[7:0] : id_opcode;

   wire [7:0]	    mc_wait_signals = {          
						 1'b0,        //wtype_stop 主动卡死
						 2'b0,        //rsv
						 pref_valid,  //wtype_pref_valid：指令缓冲有字（取指预取）
						 alu_done,    //alu done
						 cpu_done,    //本主机的总线事务完成
						 1'b0,        //wtype_bus_ready（无使用者，见上）
						 1'b1         //wtype_nowait  
						 };

   //指令执行：1 公操作,取操作码(opcode = 0, step = 0...) 
   // 2 执行：(opcode = <opcode>, step = 0,公操作完成取指的时候重置step) ->
   //3 (opcode = <opcode>, step = <finish>)下一步状态重置为 公操作
   mcode_ctrl_v2 mc(.clk(clk),
		 .rst(rst), //完全重置，包括保存的微码
		 .ce(ce),
		 .dbg_mcrst(dbg_mcrst),
		 .wait_sig_num(mc_wait_signum),
		 .wait_signals(mc_wait_signals),
		 .nrst(mctl_nrst), //主动或被动(防卡死)设置为新的opcode
		 .din(mc_din),
		 .ctrl_signal(mc_ctrl_signal),
		 .opcode(mc_opcode),
		 .mpc(mc_mpc),
		 .interrupt_pending(interrupt_pending)
		 );
   assign is_ifetch = mc_opcode == 0;
   
   //IF stage
   
   //pc pointer   
   //assign branch signs: 
   wire [7:0]		 branch_signs =
			 //blez,  bgez,   bz,     blt,    bgt,    bne,     beq,    j 
			 {alu_LQF, alu_GQF, alu_RZF, alu_LTF, alu_GTF, ~alu_PQF, alu_PQF, 1'b1};
   wire			 pc_branch = branch_signs[pc_branch_type];
   //数据暂存寄存器
   reg [31:0] data_temp [0:1];
   wire [31:0] dtmp0 = data_temp[0],
	       dtmp1 = data_temp[1];
   
   wire	       branch_happen = pc_branch && pc_branch_en && (pc_branch_type != 0);
   
   wire pc_ce = ce | dbg_pc_we;
   pcptr pc(.clk(clk),
	    .rst(rst),
	    .ce_pc(pc_ce),
	    .dbg_pc_we(dbg_pc_we),
	    .dbg_pc_val(dbg_pc_val),
	    .branch_sign(pc_branch),
	    .branch_offset(branch_happen ? dtmp0 : alu_res_comb),
	    .branch_en(pc_branch_en),
	    .pointing(pc_pointing)    
	    );

   wire [31:0] pc_next = (pc_branch && pc_branch_en)
			   ? (branch_happen ? dtmp0 : alu_res_comb)
			   : pc_pointing;
   assign cpu_pc = pc_next & ~32'h3;

   reg [31:0] past_pc;
   always@(posedge clk)
     if(rst) past_pc <= 0;
     else if (ce) begin
       if(mc_mpc == 0) past_pc <= pc_pointing;
     end
   assign dbg_past_pc = past_pc;
   assign dbg_mpc = mc_mpc;
   // watchpoint 用：微码侧的请求意图（仲裁前）。见端口列表那段的理由。
   assign dbg_cpu_req_valid = mctrl_req_valid;
   assign dbg_cpu_req_we    = mctrl_req_we;
   assign dbg_cpu_req_addr  = alu_res;

   reg         ce_q;   // 不门控 ce：停机期间也要走，才能检测恢复沿
   always@(posedge clk)
     if (rst) ce_q <= 1'b0;
     else     ce_q <= ce;

   wire        pref_pop          = ir_we;

   reg [11:0]  mpc_at_ctl;
   always@(posedge clk) mpc_at_ctl <= mc_mpc;
   wire        if_last_word   = (mpc_at_ctl == IF_LAST_MPC);
   wire        branch_taken   = pc_branch && pc_branch_en
                                && !(if_last_word && mctl_nrst);
   wire        pc_change_word = pc_branch_en && !(if_last_word && mctl_nrst);
   wire        pref_flush       = branch_taken | dbg_pc_we | (ce & ~ce_q);
   wire        pref_flush_pc_en = branch_taken | dbg_pc_we;
   wire [31:0] pref_flush_pc    = dbg_pc_we ? (dbg_pc_val & ~32'h3)
                                            : (pc_next & ~32'h3);

   instr_prefetch pref (
      .clk(clk), .rst(rst), .ce(ce),
      .flush(pref_flush), .flush_pc_en(pref_flush_pc_en), .flush_pc(pref_flush_pc),
      // "本拍控制字会改 PC"：用它（而不是 flush）门预取，理由见 instr_prefetch.v
      .branch_word(pc_change_word),
      .pref_valid(pref_valid), .pref_data(pref_data), .pref_pop(pref_pop),
      .cpu_want(mctrl_req_valid), .cpu_addr(alu_res), .cpu_wdata(bbus),
      .cpu_we(mctrl_req_we), .cpu_byte_en(mctrl_req_byte_en),
      .cpu_done(cpu_done),
      .req_valid(req_valid), .req_we(req_we), .req_addr(req_addr),
      .req_wdata(req_wdata), .req_byte_en(req_byte_en),
      .req_ready(req_ready), .req_done(req_done), .req_rdata(req_rdata_in)
      );

   //instruction_register
   instr_reg ir(.clk(clk),
		.rst(rst),
		.ce(ce),
		.we(ir_we),
		.din(pref_data),
		.instruct_out(ir_instruct_out)
		);

   //DE stage
   //instr decd
   instruction_decoder id(.instruct(ir_instruct_out),
			  .use_rdr_or_rs2(imm_use_field),
			  .opcode(id_opcode),
			  .rdr(id_rdr),
			  .rs1(id_rs1),
			  .rs2(id_rs2),
			  .simm32(id_simm32),
			  .uimm32(id_uimm32)
			  );
    
   //EX stage
   
   wire [3:0]  rf_wa  = dbg_rf_we ? dbg_rf_wa : id_rdr;
   wire [31:0] rf_wd  = dbg_rf_we ? dbg_rf_wd : alu_res_comb;
   wire        rf_we_eff = dbg_rf_we ? 1'b1 : rf_we;
   wire        rf_ce  = ce | dbg_rf_we;

   localparam CTX_BITWIDE = 5;
   localparam CSR_CTX      = 12'h000;
   // CSR 15 = 调试控制台（P3.5）。**只读**那一侧有意义：bit0 = 可以再写一个字符。
   //   写方向不进 CSR 存储（写在 CPU 内部仍是"未实现号、忽略"），由 DM 从
   //   csr_we / csr_sel / csr_d 那三根侧带线上捞走 —— 见 dbg_csr_i* 端口。
   localparam CSR_CON      = 12'h00F;

   // 存储本体。声明要排在下面两处调用（csr_decode 的实参）之前。
   reg [CTX_BITWIDE-1:0] ctx_r;

   function automatic [31:0] csr_decode;
      input [11:0] idx;
      input [CTX_BITWIDE-1:0] ctx;
      input            con_rdy;
      begin
         case (idx)
           CSR_CTX: csr_decode = {{(32-CTX_BITWIDE){1'b0}}, ctx};
           CSR_CON: csr_decode = {31'h0, con_rdy};
           default: csr_decode = 32'h0;
         endcase
      end
   endfunction

   // 指令侧：号由第一个微码字算出（data_temp[0] = R[rs2] + sext12(offset)）。
   wire [11:0] csr_sel   = data_temp[0][11:0];
   wire [31:0] csr_rdata = csr_decode(csr_sel, ctx_r, dbg_con_ready);
   wire [31:0] csr_d     = bbus;                 // CSR 写数据，走 B 总线（R[rs1]）

   // 调试侧：号取 dbg_idx 的低 4 位（窗 0x20-0x2F = CSR 0-15）。
   //   ⚠ 与指令侧**不共用**那条号线 —— 共用就会把 dm.pst 组合地带进 CPU 通路，
   //     理由见上面 csr_decode 的注释。
   wire [11:0] csr_sel_dbg   = {8'h0, dbg_idx[3:0]};
   wire [31:0] csr_rdata_dbg = csr_decode(csr_sel_dbg, ctx_r, dbg_con_ready);

   assign dbg_csr_iwe  = csr_we;
   assign dbg_csr_iidx = csr_sel;
   assign dbg_csr_iwd  = csr_d[7:0];

   wire [31:0] simm12    = {{20{ir_instruct_out[31]}}, ir_instruct_out[31:20]};

   always@(posedge clk)
     if(rst) ctx_r <= {CTX_BITWIDE{1'b0}};
     else if (ce | dbg_csr_we) begin
        if (dbg_csr_we) begin
           if (csr_sel_dbg == CSR_CTX)
             ctx_r <= dbg_csr_wd[CTX_BITWIDE-1:0];
        end else if (csr_we && csr_sel == CSR_CTX) begin
           ctx_r <= csr_d[CTX_BITWIDE-1:0];
        end
     end

   regf rf(.clk(clk),
	   .rst(rst),
	   .ce(rf_ce),
	   .ctx(ctx_r),
	   .ra1(id_rs1),
	   .ra2(id_rs2),
	   .wa(rf_wa),
	   .we(rf_we_eff), 
	   .regA(dbg_idx[3:0]),
	   .dbg_sel(dbg_sel),
	   // DM 当前只读"当前组"。等调试口有组索引了再改成 DM 送来的值。
	   .dbg_ctx(ctx_r),
	   .regV(rf_regV),
	   .wd(rf_wd),
	   .rd1(rf_rd1),
	   .rd2(rf_rd2)
	   );
    
   //alu

   always@(posedge clk)
     if (ce) alu_res = alu_res_comb;

   reg [5:0] alu_flags;
   always@(posedge clk)
     if (rst)     alu_flags = 6'b0;
     else if (ce) alu_flags = {alu_LQF, alu_GQF, alu_LTF, alu_GTF, alu_RZF, alu_PQF};

   alu au(.param_in_1(abus),
	  .param_in_2(bbus),
	  .clk(clk),
	  .rst(rst),
	  .ce(ce),
	  .result(alu_res_comb),
	  .operate(alu_operate),
	  .done(alu_done),
	  .RZF(alu_RZF),
	  .PQF(alu_PQF),
	  .GTF(alu_GTF),
	  .LTF(alu_LTF),
	  .GQF(alu_GQF),
	  .LQF(alu_LQF)	  
	  );

   always@(posedge clk)
     if (rst) begin
       data_temp[0] = 0;
       data_temp[1] = 0;
     end else if (ce) begin
       if(is_ifetch)begin
	 data_temp[0] = 0;
	 data_temp[1] = 0;
       end else if(dtmp_we)
	 begin
	   //第一个用于通用的数据暂存，第二个用于暂存b总线数据
	   data_temp[0] = alu_res_comb;
	   data_temp[1] = bbus;
	 end
     end
   

   wire [3:0] bus_sel[1:0];
   assign bus_sel[0] = abus_sel;
   assign bus_sel[1] = bbus_sel;

   reg [31:0] bus[1:0];
   integer    i;
   always @(*) 
     for (i = 0; i < 2; i = i + 1) 
       case (bus_sel[i])
         0: bus[i] = 32'b0;
	 default: bus[i] = 32'b0;
         1:  bus[i] = req_rdata;
         2:  bus[i] = iret_addr_in;
         3:  bus[i] = isr_entry;
         4:  bus[i] = pc_pointing;
         5:  bus[i] = 4;
         6:  bus[i] = id_simm32;
         7:  bus[i] = id_uimm32;
         8:  bus[i] = rf_rd1;
         9:  bus[i] = rf_rd2;
         10: bus[i] = alu_res;
	 11: bus[i] = data_temp[0];
	 12: bus[i] = data_temp[1];
	 13: bus[i] = past_pc;
	 // 14/15 是 CSR 机制专用的两项（见上面「CSR 文件」那一节）。
	 //   ⚠ 14/15 是 bus_sel 仅剩的两个空位，用掉就没有了 —— 所以
	 //     "多一个内部寄存器"以后只能走这条通用的 CSR 读口，不能再开新源。
	 14: bus[i] = csr_rdata;
	 15: bus[i] = simm12;
       endcase 

assign abus = bus[0];
assign bbus = bus[1];

   reg [11:0] dbg_mpc_r;
   reg        dbg_intr_pending_r;
   reg [7:0]  dbg_bus_r;
   always@(posedge clk)
     if(rst) begin
        dbg_mpc_r          <= 12'h0;
        dbg_intr_pending_r <= 1'b0;
        dbg_bus_r          <= 8'h0;
     end else begin
        dbg_mpc_r          <= mc_mpc;
        dbg_intr_pending_r <= interrupt_pending;
        dbg_bus_r          <= {req_valid, req_we, mctrl_req_byte_en, req_done, req_ready};
     end

   always@(*) begin
      if (dbg_csr_re) dbg_val = csr_rdata_dbg;
      else
      case (dbg_idx)
	8'h10:   dbg_val = pc_pointing;                       // PC（下一条取指地址）
	8'h11:   dbg_val = past_pc;                           // CUR_PC（当前指令地址）
	8'h12:   dbg_val = {20'h0, dbg_mpc_r};          // mpc 的 posedge 副本，见上
	8'h13:   dbg_val = {24'h0, mc_opcode};
	8'h14:   dbg_val = mc_ctrl_signal;                    // 当前微指令控制字
	8'h15:   dbg_val = ir_instruct_out;                   // 当前指令字
	8'h16:   dbg_val = {26'h0, alu_flags};                // 快照，见上面 alu_flags
	8'h17:   dbg_val = {29'h0, is_ifetch, isr_running, dbg_intr_pending_r};
	8'h18:   dbg_val = iret_addr_in;                      // 真身在 intr_ctrl 的 MMIO 0x3E0
	8'h19:   dbg_val = data_temp[0];
	8'h1A:   dbg_val = data_temp[1];
	8'h1B:   dbg_val = alu_res;
	8'h1C:   dbg_val = req_addr;
	8'h1D:   dbg_val = req_wdata;
	8'h1E:   dbg_val = {24'h0, dbg_bus_r};   // 打一拍的副本，见上面 dbg_bus_r
	8'h1F:   dbg_val = isr_entry;
	default: dbg_val = rf_regV;                           // 0x00-0x0F = r0..r15
      endcase
   end

endmodule
