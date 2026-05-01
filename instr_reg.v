module instr_reg#
  (
    parameter data_msb = 32, 
    parameter data_msb_pos = data_msb - 1
   )
  (
   input			 we,
   input			 clk,
   input			 rst, 
   input [data_msb_pos:0]	 din,
   output reg [data_msb_pos:0] instruct_out
   );

   always @(posedge clk) begin
      if(rst)instruct_out <= 0;
      else if (we) instruct_out <= din; 
   end

endmodule
