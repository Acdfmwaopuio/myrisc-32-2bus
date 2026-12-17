module pcptr #
  (
   parameter data_msb = 32,   
   parameter data_msb_pos = data_msb - 1
   )
   (
   input		   clk,
			   rst,
   input		   ce_pc,
   input		   dbg_pc_we,
   input [data_msb_pos:0]  dbg_pc_val,
   input [data_msb_pos:0]  branch_offset,
   input		   branch_sign,
			   branch_en,
   output [data_msb_pos:0] pointing
   );
   
   reg [data_msb_pos:0] data;
   
   assign pointing = data;

   always @ (posedge clk) begin
      if (rst)
	data <= 0;
      else if (ce_pc) begin
	 // 调试写 PC：优先于正常分支
	 if (dbg_pc_we)
	   data <= dbg_pc_val & (~32'h3);
	 //允许分支且发生分支
	 else if (branch_sign && branch_en)
	   data <= branch_offset & (~32'h3);
	 // 两条都没中就是保持：原来那句无条件的 `data = data & ~2'b11` 只是对齐，
	 // 而 data 里的值本来就已经对齐了，所以"保持"与它等价。
      end
   end
endmodule
