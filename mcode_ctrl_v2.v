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
   wire [11:0] mpc = opcode + step; //micro pc

   reg [11:0]  opcode_entries_map [0 : (1<<8)-1];
   
   function [31:0] assign_ctrl_signal;
      input [11:0] __mpc;
      begin
	 if(interrupt_pending) assign_ctrl_signal = 32'h20000017;
	 else assign_ctrl_signal = mcode[__mpc];
      end
   endfunction
   
   assign ctrl_signal = assign_ctrl_signal(mpc);

   always@(posedge clk)
	if(rst)begin
`ifdef test // 初始化微码和映射文件
	   $display("reading microcode...");
	   $readmemh("./data/mcode_init.hex", mcode);
	   $display("reading opcode entries...");
	   $readmemh("./data/oem.hex", opcode_entries_map);
`endif
	end
   
   always@(posedge clk)begin
      //被机器全局重置或者是被触发单独重置
      if(rst || !nrst) begin  
	 opcode = 0;
	 step = 0;
      end
      else begin
	 case(opcode)
	   
	   0:case(step)
	       8'h0:
		 if(interrupt_pending)begin
		    opcode = 0;
		    step = 0;
		 end
		 else step++;
	       
		 8'h1, 8'h2:
		 step++;
	       
	       8'h3:begin
		  //加载新的操作码并重置step，不需要we信号了
		  opcode = din;
		  step = 0; 
	       end
	       default:step = 0;
	     endcase // case (step)
	   
	   default://没有等待信号无效
	     if(wait_signals[wait_sig_num])
	       step++;
	   
	 endcase // case (opcode)
      end // else: !if(rst || !nrst)
   end // always@ (posedge clk)
   
endmodule
