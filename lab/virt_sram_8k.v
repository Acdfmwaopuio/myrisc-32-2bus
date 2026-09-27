module virt_sram_8k
  (
   input	     clk, rst, we,
   input [3:0]	     strb,
   input [10:0]	     addr,
   input [31:0]	     wdata,
   output reg [31:0] rdata
   );
   reg [31:0] mem [0:(1<<11)-1];
   
   always@(posedge clk)
     if(rst) rdata = 0;
     else rdata <= mem[addr];

   always@(posedge clk)
     if(we)begin
	if(strb[0]) mem[addr][ 7: 0] = wdata[ 7: 0];
	if(strb[1]) mem[addr][15: 8] = wdata[15: 8];
	if(strb[2]) mem[addr][23:16] = wdata[23:16];
	if(strb[3]) mem[addr][31:24] = wdata[31:24];	
     end
endmodule
