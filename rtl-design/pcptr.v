module pcptr #
  (
   parameter data_msb = 32,   
   parameter data_msb_pos = data_msb - 1
   )
   (
   input		   clk,
			   rst,
   // ---- 调试支持（P3：门控时钟 → 时钟使能）----
   //   ce_pc = ce | dbg_pc_we，由 cpu 侧算好传进来：
   //     跑着的时候它就等于 ce；停机期间只有调试写那一拍为 1。
   //   这样"改 PC"就是"只给这一级一个边沿"，不会连累 mpc / iret_addr。
   input		   ce_pc,
   input		   dbg_pc_we,
   input [data_msb_pos:0]  dbg_pc_val,
   // ----------------------------------------------
   input [data_msb_pos:0]  branch_offset,
   input		   branch_sign,
			   branch_en,
   output [data_msb_pos:0] pointing
   );
   
   reg [data_msb_pos:0] data;
   
   assign pointing = data;

   // ⚠ 从 `posedge ~clk` 换成 `negedge clk`：沿完全一样，只是把"取反时钟"
   //   换成"同一个时钟的另一个沿"，好让 ce 能直接门住它（见 regf.v 的同类说明）。
   // rst 放在 ce 外面是**有意的**：复位必须无条件生效，否则"停机状态下复位"
   //   会因为没有使能而复位不掉（DM 的 RESET 会把 debug_stop 撤掉，
   //   所以正常情况下 ce 也是 1；这条是双保险）。
   always @ (negedge clk) begin
      if (rst)
	data = 0;
      else if (ce_pc) begin
	 // 调试写 PC：优先于正常分支
	 if (dbg_pc_we)
	   data = dbg_pc_val;
	 //允许分支且发生分支
	 else if (branch_sign && branch_en)
	   data = branch_offset;
	 
	 //强制对齐4byte
	 data = data & (~2'b11);
      end
   end
endmodule
