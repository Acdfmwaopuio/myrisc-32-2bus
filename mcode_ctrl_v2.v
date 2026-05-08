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
   wire [11:0] mpc = opcode_entries_map[opcode] + step; //micro pc

   //控制信号生成逻辑
   function [31:0] assign_ctrl_signal;
      input [11:0] __mpc;
      begin
	 case(opcode)
	   0:
	     case(step)
	       0:if(interrupt_pending) assign_ctrl_signal = 32'h20000017;
	       else assign_ctrl_signal = 32'h1001400;
	       1:assign_ctrl_signal = 32'h0207D400;
	       2:assign_ctrl_signal = 32'h8007D400;
	       3:assign_ctrl_signal = 32'h09001000;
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
   
   always@(posedge clk)begin
      //被机器全局重置或者是被触发单独重置
      if(rst) begin  
	 opcode = 0;
	 step = 0;
      end else begin
	 case(opcode)
	   
	   0:case(step)
	       8'h0:
		 if(interrupt_pending)begin
		    opcode = 0;
		    step = 0;
		 end
		 else 
		   step++;
	       
	       8'h1, 8'h2:
		 step++;
	       
	       8'h3:begin
		  //加载新的操作码并重置step
		  opcode = din;
		  step = 0; 
	       end
	       
	       default:
		  step = 0;
	       
	     endcase // case (step)
	   
	   default:
	     //指令结束后主动或者被动（未实现指令）回到取指令
	     if(!nrst)begin 
		opcode = 0;
		step = 0;
	     end else//没有需要等待的信号
	       if(wait_signals[wait_sig_num])
		 step++;
	   
	 endcase // case (opcode)
      end // else: !if(rst || !nrst)
   end // always@ (posedge clk)
   
endmodule
