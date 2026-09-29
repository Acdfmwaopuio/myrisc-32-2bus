module dualport_mem#
  (
    parameter data_width = 8,
   addr_width = 11,
   capacity = 1 << addr_width
   )
   (  
      input			  clk, rst,
				  we, 
      input [addr_width-1:0]	  addr1, addr2,
      input [data_width-1:0]	  din, 
      output reg [data_width-1:0] dout
      );
   reg [data_width-1:0] mem [capacity-1:0];
   
   always@(posedge clk) 
     if(we) mem[addr1] = din;
   
   always@(posedge clk) 
     if(rst) dout = 0;
     else dout = mem[addr2];
                
   integer i;
   initial begin 
      dout = 0;
      for(i = 0; i < capacity; i = i + 1)
	mem[i] = 0;
   end
endmodule
