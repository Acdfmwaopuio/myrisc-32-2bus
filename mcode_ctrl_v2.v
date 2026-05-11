module mcode_ctrl_v2 //采用可压缩的索引驱动的微程序控制器
  (
    input	     clk, rst, nrst, interrupt_pending,
    input [7:0]	     din, wait_signals,
    input [2:0]	     wait_sig_num,
    output [31:0]    ctrl_signal,
    output reg [7:0] opcode,
   step
   );
   //为了适应使用的FPGA BRAM最多512word/32bit(9位地址宽度)
   reg [31:0] mcode [0: ((1 << 10) - 1)];

   reg [11:0]  opcode_entries_map [0 : (1<<8)-1];

   //插入一个流水线寄存器避免两次查表(实验性)
   /*
   reg [11:0]  entry;
   always@(negedge clk)
     if(rst || !nrst) entry = 0;
     else if (opcode != 0 && step == 0)
       entry = opcode_entries_map[opcode];
   */
   wire [11:0] entry = opcode_entries_map[opcode];
   
   wire [11:0] mpc = entry + step; //micro pc

   //控制信号生成逻辑
   function [31:0] assign_ctrl_signal;
      input [11:0] __mpc;
      begin
	 case(opcode)
	   0:
	     case(step)
	       //最大化控制器自由度和可读性
	       0:if(interrupt_pending) assign_ctrl_signal = 32'h20000017;
	       else assign_ctrl_signal = mcode[__mpc];
	       
	       default:
	       assign_ctrl_signal = mcode[__mpc];
	     endcase // case (step)
	   default:
	     assign_ctrl_signal = mcode[__mpc];
	 endcase // case (opcode)
      end
   endfunction
   
   assign ctrl_signal = assign_ctrl_signal(mpc);

   integer i,j;
   
   always@(posedge clk)
     if(rst)begin
`ifdef test // 初始化微码和映射文件
	$display("reading microcode...");
	for(i = 0; i < (1 << 10); i=i+1) mcode[i] = 0;
	$readmemh("./data/mcode_init.hex", mcode);
	$display("reading opcode entries...");
	for(j = 0; i < (1 << 8); j=j+1) opcode_entries_map[j] = 0;
	$readmemh("./data/oem.hex", opcode_entries_map);
`endif
     end

   
   localparam wtype_nowait    = 0,
	      wtype_bus_ready = 1,
	      wtype_bus_done  = 2,
	      wtype_alu_done  = 3,
	      wtype_stop      = 7;

   wire	      get_instr_opcode = opcode == 0 && step == 3;
   always@(posedge clk)begin
      if(rst || (!nrst && !get_instr_opcode))begin // 机器重置或者指令结束的重置
	 opcode = 0;
	 step = 0;
      end else //取指令：仅仅重置操作码
      if(get_instr_opcode)begin
	 opcode = din;
	 step = 0;
      end
      else 
	begin
`define assign_wait_signal(sig_num) if(wait_signals[sig_num])step++
	   case (wait_sig_num)
	     default        : ;
	     wtype_stop     : ;
	     wtype_bus_ready: `assign_wait_signal(wtype_bus_ready);
	     wtype_bus_done : `assign_wait_signal(wtype_bus_done);
	     wtype_alu_done : `assign_wait_signal(wtype_alu_done);
	     wtype_nowait   : step++;
	   endcase
	end
   end
   
endmodule
