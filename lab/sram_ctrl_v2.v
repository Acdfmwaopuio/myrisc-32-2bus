module sram_ctl
  (
   input	     clk, rst,
   input	     req_we, req_valid,
   input [3:0]	     req_strb,
   input [10:0]	     req_addr,
   input [31:0]	     req_wdata,
   output reg [31:0] req_rdata,
   output	     req_ready, req_done
   );
   always@(posedge clk);
   
endmodule
