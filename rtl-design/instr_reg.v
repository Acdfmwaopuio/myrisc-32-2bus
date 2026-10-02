module instr_reg#
  (
    parameter data_msb = 32, 
    parameter data_msb_pos = data_msb - 1
   )
  (
   input			 we,
   input			 clk,
   input			 rst, 
   input			 ce,	 // 时钟使能（P3）：0 = 冻结
   input [data_msb_pos:0]	 din,
   output reg [data_msb_pos:0] instruct_out
   );

   // rst 放在 ce 外面：复位必须无条件生效（见 pcptr.v 的同款说明）
   always @(posedge clk) begin
      if(rst)instruct_out <= 0;
      else if (ce && we) instruct_out <= din; 
   end

endmodule
