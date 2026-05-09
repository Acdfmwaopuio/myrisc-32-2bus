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
    output reg [7:0]	  dout
    );
      
   reg [7:0] data [addr_msb:0];
   
   integer i;   
   always@(posedge clk)
     if(rst)begin 
	for(i = 0; i < capacity; i=i+1)
	 data[i] = 0;
	$readmemh("./data/ram_init.hex", data, 0, addr_msb);
     end       
     else
       if(sel)
	 if(we) data[addr] = din;
	 else dout = data[addr];
       else dout = 0;
      
endmodule
