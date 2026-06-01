module pcptr #
  (
   parameter data_msb = 32,   
   parameter data_msb_pos = data_msb - 1
   )
  (
   input		   clk,
			   rst,
			   fw_en,
   input [data_msb_pos:0]  branch_offset,
   input		   branch_sign,
			   branch_en,
   output [data_msb_pos:0] pointing
   );
   
   reg [data_msb_pos:0] data;
   
   assign pointing = data;
   
   always @ (posedge ~clk) begin
      /*
      if(fw_en)begin
	 if(branch_sign)
	   data = branch_offset;
	 else 
	   data = data + 4;
      end*/
     
      if(fw_en)
	//允许分支且发生分支
	 if(branch_sign && branch_en)
	   data = branch_offset;
      
      //强制对齐4byte
      data = data & (~2'b11);
      if(rst)data = 0;
   end
endmodule
