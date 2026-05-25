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
   string  hex;
   always@(posedge clk)
     if(rst)begin 
	for(i = 0; i < capacity; i=i+1)
	 data[i] = 0;
`ifdef test
//	if (!$value$plusargs("mem_init=%s", hex))
	  hex = "./data/ram_init.hex";
	$display("loading sram from %s ...", hex);
	$readmemh(hex, data, 0, addr_msb);
`endif
     end       
     else
       if(sel)
	 if(we) data[addr] = din;
	 else dout_reg = data[addr];
       else dout_reg = 0;
      
endmodule
