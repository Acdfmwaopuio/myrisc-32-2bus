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
   // ⚠ 这一段原来用的是**阻塞赋值**（`data = ...`）。综合出来是一样的（就是个
   //   触发器），但**仿真语义不一样**：iverilog 里阻塞赋值在 active 区当场生效，
   //   于是同一个 posedge 上读 `pc_pointing` 的 intr_ctrl（非阻塞采样）会读到
   //   **刚写进去的新值**；而真实硬件两边都是触发器，采到的是**沿前的旧值**。
   //
   //   这个差异正好把 iret_addr 的一个 bug 藏住了：分支改写 PC 的微指令就是该
   //   指令的最后一条，mpc 紧跟着回到 0 就是中断可以进来的那一拍 ——
   //   「分支刚生效就被中断」时，硬件里 iret_addr 拿到的是 fall-through。
   //   （现象见 threads/README.md：条件分支回边的循环会被中断提前打断。）
   //
   //   改成非阻塞之后，仿真和综合**语义一致**，run_iret_branch.sh 才真的守得住
   //   这条；配套的修法在 cpu_2bus_ver.v 的 cpu_pc 赋值处。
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
