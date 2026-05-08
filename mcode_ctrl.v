module mcode_ctrl
(
 input		  clk, rst, we, intr_pending,
 input [7:0]	  din, wait_signals,
 input [2:0]	  wait_sig_num,
 output [31:0]	  ctrl_signal,
 output reg [7:0] opcode,
 output reg [3:0] step
);
   reg [31:0] mcode [((1 << 11) - 1):0];
   
   function [31:0] assign_ctrl_signal;
      input [7:0] opcode;
      input [3:0] step;
      
      case(opcode)
	8'h0:
	   assign_ctrl_signal = intr_pending ? 
				32'h20000017 : mcode[{opcode, step}];
		       
	default:
	  assign_ctrl_signal = mcode[{opcode, step}];
      endcase // case (op_st)
      
   endfunction // assign_ctrl_signal  
      
   assign ctrl_signal = assign_ctrl_signal(opcode, step);

   localparam wtype_nowait    = 0,
	      wtype_bus_ready = 1,
	      wtype_bus_done  = 2,
	      wtype_alu_done  = 3,
	      wtype_stop      = 7;
   
   integer   i;


always@(posedge clk)begin
   if(rst)begin
      opcode = 0;
      step = 0;
      for(i = 0; i < 4096; i = i + 1) 
        mcode[i] = 32'b0;
`ifdef test // 初始化微码
      $display("reading microcode...");
      $readmemh("./data/mcode_init.hex", mcode);
`endif
   end
   else if(we)begin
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
