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
   // 注意：为了防止发生时钟竞争，在设计带有寄存器的组件时候应该注意：
   // 状态更新和数据更新应该分别发生于时钟的上升和下降沿

   wire [31:0] abus, bbus, alu_res;
   wire [3:0]  abus_sel, bbus_sel;
      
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
      else if(!interrupt_pending && !isr_running)
	iret_addr <= pc.pointing; //备份pc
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

   //pc分支偏移由alu运算结果决定，现在pc本体设为只支持绝对偏移跳转
   //需要注意的是，pc指向会被强制对齐
   pcptr pc(.clk(clk),
	    .rst(rst),
	    .branch_sign(pc_branch),
	    .branch_offset(alu_res),
	    .fw_en(pc_fw_en),
	    .abs_addr(1)	    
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
   
   //regfile 写入数据由alu运输结果决定
   regf rf(.clk(clk),
	   .rst(rst),
	   .ra1(id.rs1),
	   .ra2(id.rs2),
	   .wa(id.rdr),
	   .we(rf_we), 
	   .regA(4'b0),
	   .wd(alu_res)
	   );
   
   //alu
   wire [data_digits - 1:0] alup2 = alup2_sel ? id.simm32 : rf.rd2;
   
   alu au(.param_in_1(abus),
	  .param_in_2(bbus),
	  .clk(clk),
	  .rst(rst),
	  .result(alu_res)	  
	  );

   //MA stage
   
   //内存总线的请求地址由alu决定
   assign req_addr = alu_res;
   
   // 内存总线的写数据由bbus决定
   assign req_wdata = bbus;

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
