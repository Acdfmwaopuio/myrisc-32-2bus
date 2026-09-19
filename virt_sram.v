module virt_sram#
  (
    parameter 
   addr_bits = 16,
   capacity = 1 << addr_bits,
   addr_msb = capacity - 1
   )
   (
    input		  clk, we, rst, sel,
    input [addr_bits-1:0] addr,
    input [7:0]		  din,
    output [7:0]	  dout
    );
      
   reg [7:0] data [addr_msb:0],
	     dout_reg;
   assign dout = sel ? dout_reg : 0;
      
   integer i;
   
   localparam hex = "/tmp/main.hex";
   always@(posedge clk)
     if(rst) dout_reg = 0;
     else dout_reg = data[addr];

   always@(posedge clk)
     if(sel && we) data[addr] = din;
   
   initial begin
`ifdef test
	for(i = 0; i < capacity; i=i+1)
	 data[i] = 0;
`endif
	$display("loading sram from %s ...", hex);
	$readmemh(hex, data, 0, addr_msb);
   end
   
endmodule
