module pcptr #
  (
   parameter data_msb = 32,   
   parameter data_msb_pos = data_msb - 1
   )
  (
   input		   clk,
   input		   rst,
   input		   fw_en,
   input [data_msb_pos:0]  branch_offset,
   input		   branch_sign,
   input		   abs_addr, //如果是则为绝对跳转
   output [data_msb_pos:0] pointing
   );
   
   reg [data_msb_pos:0] data;
   
   assign pointing = data;
   
   always @ (posedge ~clk) begin
      if(fw_en)begin
	 if(branch_sign)
	   if(abs_addr)data = branch_offset;
	   else data = data +  branch_offset;
	 else data = data + 4;
      end
      //强制对齐4byte
      data = data & (~2'b11);
      if(rst)data = 0;
   end
endmodule
