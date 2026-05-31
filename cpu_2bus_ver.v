module cpu #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk,rst,

     input			     intr,
     input [7:0]		     irq_lines,	  //中断接口
     input [data_digits - 1:0]	     isr_entry,	  // 中断入口

    //handshake总线(自制),其中clk rst共用cpu本体的
    //对外接口
     input wire			     req_done,  //外部请求传输完成脉冲
				     req_ready, //外部总线设备就绪
     input wire [data_digits - 1:0]  req_rdata_in, //读数据
    //输出信号内外复用
     output wire		     req_we,	  // 写使能，低电平为读取
     output reg [data_digits - 1:0]  req_addr,	  // 请求地址
     output wire [data_digits - 1:0] req_wdata,	  // 写数据
     output wire		     req_valid,	  // 请求有效
     output wire [data_bytes - 1:0]  req_byte_en  // 字节使能
    );
   // 注意：为了防止发生时钟竞争，在设计带有寄存器的组件时候应该注意：
   // 状态更新和数据更新应该分别发生于时钟的上升和下降沿

   wire [31:0] abus, bbus;
   wire [3:0] abus_sel, bbus_sel
   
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
     mc.opcode == 0 && mc.step == 0 && 
     intr && (!isr_running);
   
   always@(posedge clk)begin//属于状态更新
      if(rst)begin
	 req_addr = 0;
	 iret_addr = 0;
      end
      if(!interrupt_pending && !isr_running)
	iret_addr <= pc.pointing + 4;
   end

   localparam opcode_iret = 8'h50;
   
   wire iret_pending = mc.opcode == opcode_iret && 
	mc.step == 0;
   
   always@(posedge clk)begin
      if(rst || iret_pending)isr_running = 0;
      else if(interrupt_pending)isr_running = 1;
   end
   
   //IF-DE-EX-MA-WB
   
   //微码控制信号定义文件
`include "mctrl_signal_bitmap.vh"
   
   //micro prgram controller
   wire [7:0]	    mc_wait_signals = {          
						 1'b0,      //wtype_stop 主动卡死
						 3'b0,      //rsv
						 au.done,   //alu done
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
		 .din(id.opcode),
		 .interrupt_pending(interrupt_pending)
		 ); 
   //IF stage
   
   //pc pointer   
   //assign branch signs: 
   wire [7:0]		 branch_signs =
			 //blez,  bgez,   bz,     blt,    bgt,    bne,     beq,    j 
			 {au.LQF, au.GQF, au.RZF, au.LTF, au.GTF, ~au.PQF, au.PQF, 1'b1};
   wire			 pc_branch = pc_branch_en && branch_signs[pc_branch_type];

   localparam pds_simm32 = 0, pds_rd1_simm32 = 1,
	      pds_iret = 2, pds_isr = 3;
   
   reg [31:0] pc_branch_offset;
   always@(*)
      case(pc_din_sel)
	pds_simm32: pc_branch_offset = id.simm32; //立即数
	pds_rd1_simm32: pc_branch_offset = rf.rd1 + id.simm32; //寄存器值
	pds_iret: pc_branch_offset = iret_addr; //中断返回
	pds_isr: pc_branch_offset = isr_entry; //ISR入口
      endcase // case (pc_din_sel)

   //需要注意的是，pc指向会被强制对齐
   pcptr pc(.clk(clk),
	    .rst(rst),
	    .branch_sign(pc_branch),
	    .branch_offset(pc_branch_offset),
	    .fw_en(pc_fw_en),
	    .abs_addr(pc_abs_addr)	    
	    );

   //instruction_register
   instr_reg ir(.clk(clk),
		.rst(rst),
		.we(ir_we),
		.din(req_rdata)
		);

   //DE stage
   //instr decd
   instruction_decoder id(.instruct(ir.instruct_out),
			  .use_rdr_or_rs2(imm_use_field)
			  );
   
   //EX stage
   //枚举寄存器堆数据来源
   localparam rf_wd_sel_uimm32 = 0, rf_wd_sel_alu = 1, 
	      rf_wd_sel_pc = 2, rf_wd_sel_rdmem = 3;   
   //定义数据来源
   reg [data_digits - 1:0] rf_wd;
   always@(*)
     case(rf_wd_src_sw)
       rf_wd_sel_uimm32: rf_wd = id.uimm32;
       rf_wd_sel_alu: rf_wd = au.result;
       rf_wd_sel_pc:rf_wd = pc.pointing + 4; //jalr jal使用
       rf_wd_sel_rdmem:rf_wd = req_rdata;
     endcase // case (rf_wd_src_sw)
   
   //regfile
   regf rf(.clk(clk),
	   .rst(rst),
	   .ra1(id.rs1),
	   .ra2(id.rs2),
	   .wa(id.rdr),
	   .we(rf_we), //WB //rf_we to assign
	   .regA(4'b0),
	   .wd(rf_wd)
	   );
   
   //alu
   wire [data_digits - 1:0] alup2 = alup2_sel ? id.simm32 : rf.rd2;
   
   alu au(.param_in_1(rf.rd1),
	  .param_in_2(alup2),
	  .clk(clk),
	  .rst(rst)	  
	  );

   //MA stage
   
   //枚举内存占用状态
   localparam mstat_nop = 0, mstat_ifetch = 1, 
	      mstat_load = 2, mstat_store = 3;  
   
   always@(*)
     case(mem_using_stat)
       //无占用状态
       mstat_nop:               req_addr = 0;
       //对应取指令阶段
       mstat_ifetch:            req_addr = pc.pointing;
       //对应load/store指令,指令的rs2/rdr字段作为simm32的低16位：imm16的高4位
       mstat_load, mstat_store: req_addr = rf.rd1 + id.simm32;
     endcase
   
   // 内置ram片选信号
   assign req_wdata = mem_using_stat == mstat_store ? rf.rd2 : 0;

   function [31:0] bus_mux;
      input [3:0] sel;
      case(sel)
	0, default: 
	  bus_mux = 0;
	
	1: bus_mux = req_rdata;//外部总线
	2: bus_mux = iret_addr;
	3: bus_mux = isr_entry;
	4: bus_mux = pc.pointing;
	5: bus_mux = 4;
	6: bus_mux = id.simm32;
	7: bus_mux = id.uimm32;
	8: bus_mux = rf.rd1;
	9: bus_mux = rf.rd2;	
	10:bus_mux = au.result;	
      endcase
   endfunction // bus_mux

   assign abus = bus_mux(abus_sel);
   assign bbus = bus_mux(bbus_sel);
   
endmodule
