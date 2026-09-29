module cpu #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			    clk,rst,

     input			    intr,
     input [7:0]		    irq_lines,	  //中断接口
     input [data_digits - 1:0]	    isr_entry,	  // 中断入口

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
     output wire [data_bytes - 1:0] req_byte_en	  // 字节使能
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
   wire [3:0]  alu_operate;
   wire        alu_RZF, alu_PQF, alu_GTF, alu_LTF, alu_GQF, alu_LQF;
   wire [31:0] ir_instruct_out;
   wire [7:0]  id_opcode;
   wire [3:0]  id_rdr, id_rs1, id_rs2;
   wire [31:0] id_simm32, id_uimm32;
   wire [31:0] rf_rd1, rf_rd2;
      
   reg [data_digits - 1:0] req_rdata;
   always@(*)begin
      req_rdata[7:0] = req_byte_en[0] ? req_rdata_in[7:0] : 0;
      req_rdata[15:8] = req_byte_en[1] ? req_rdata_in[15:8] : 0;
      req_rdata[23:16] = req_byte_en[2] ? req_rdata_in[23:16] : 0;
      req_rdata[31:24] = req_byte_en[3] ? req_rdata_in[31:24] : 0;      
   end
      
   reg [31:0] iret_addr;
   reg	      isr_running;
      
   /*
    正常运行：isr_running = 0;intr = 0;
    发生中断：isr_running = 0;intr = 1;
    陷入中断：isr_running = 1;intr = 1;
    当前ISR执行完毕：opcode = iret,isr_running = 1; 
    然后返回正常运行状态或者执行下一个ISR
    */
wire interrupt_pending = //取指令时进行中断检测
     mc_mpc == 0 && intr && !isr_running;
   
   always@(posedge clk) //属于状态更新
      if(rst)
	iret_addr = 0;
      else if(!interrupt_pending && !isr_running)
	iret_addr <= pc_pointing; //备份pc
   
   localparam opcode_iret = 8'h50;
   
   wire iret_pending = mc_opcode == opcode_iret && 
	mc_mpc == 0;
   
   always@(posedge clk)
     if(rst || iret_pending)
       isr_running = 0;
     else if(interrupt_pending)
       isr_running = 1;
   
   //IF-DE-EX-MA-WB
   
   //微码控制信号定义文件
`include "mctrl_signal_bitmap_v2.vh"
   
   //micro prgram controller
   wire [7:0]	    mc_wait_signals = {          
						 1'b0,      //wtype_stop 主动卡死
						 3'b0,      //rsv
						 alu_done,  //alu done
						 req_done,  //总线设备工作完成
						 req_ready, //总线设备就绪
						 1'b1       //wtype_nowait  
						 };

   //指令执行：1 公操作,取操作码(opcode = 0, step = 0...) 
   // 2 执行：(opcode = <opcode>, step = 0,公操作完成取指的时候重置step) ->
   //3 (opcode = <opcode>, step = <finish>)下一步状态重置为 公操作
   mcode_ctrl_v2 mc(.clk(clk),
		 .rst(rst), //完全重置，包括保存的微码
		 .wait_sig_num(mc_wait_signum),
		 .wait_signals(mc_wait_signals),
		 .nrst(mctl_nrst), //主动或被动(防卡死)设置为新的opcode
		 .din(id_opcode),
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
   
   reg	      branch_happen;
   always @ (posedge clk)
     if(rst || is_ifetch)
       branch_happen = 0;
   //跳转类型为有条件跳转且跳转信号为1且允许跳转
     else if(pc_branch && pc_branch_en && (pc_branch_type != 0))
       branch_happen = 1;
   
   //pc分支偏移由alu运算结果决定，现在pc本体设为只支持绝对偏移跳转
   //需要注意的是，pc指向会被强制对齐
   pcptr pc(.clk(clk),
	    .rst(rst),
	    .branch_sign(pc_branch),
	    .branch_offset(branch_happen ? dtmp0 : alu_res_comb),
	    //.fw_en(pc_fw_en),
	    .branch_en(pc_branch_en),
	    .pointing(pc_pointing)    
	    );

   // 取指最后一拍锁存本指令地址：此刻 pc_pointing 尚未自增，正是该指令的地址
   reg [31:0] past_pc;
   always@(negedge clk)
     if(rst) past_pc <= 0;
     else if(mc_mpc == 3) past_pc <= pc_pointing;

   //instruction_register
   instr_reg ir(.clk(clk),
		.rst(rst),
		.we(ir_we),
		.din(req_rdata),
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
   
   //regfile 写入数据由alu运输结果决定
   regf rf(.clk(~clk),
	   .rst(rst),
	   .ra1(id_rs1),
	   .ra2(id_rs2),
	   .wa(id_rdr),
	   .we(rf_we), 
	   .regA(4'b0),
	   .wd(alu_res_comb),
	   .rd1(rf_rd1),
	   .rd2(rf_rd2)
	   );
   
   //alu

   always@(posedge clk) alu_res = alu_res_comb;
   
   alu au(.param_in_1(abus),
	  .param_in_2(bbus),
	  .clk(clk),
	  .rst(rst),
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
     if(rst || is_ifetch)begin
       data_temp[0] = 0;
       data_temp[1] = 0;
     end else if(dtmp_we)
       begin
	  //第一个用于通用的数据暂存，第二个用于暂存b总线数据
	  data_temp[0] = alu_res_comb;
	  data_temp[1] = bbus;
       end
   
   //MA stage
   
   //内存总线的请求地址由alu决定
   assign req_addr = alu_res;
   
   // 内存总线的写数据由bbus决定
   assign req_wdata = bbus;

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
         2:  bus[i] = iret_addr;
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
       endcase 

assign abus = bus[0];
assign bbus = bus[1];
      
endmodule
