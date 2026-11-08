module mcode_ctrl_v2 //采用可压缩的索引驱动的微程序控制器
  (
    input	      clk, rst, nrst, interrupt_pending,
    input	      ce,          // 时钟使能（P3）：0 = 冻结整个微码控制器
    input	      dbg_mcrst,   // 调试复位微码时序：mpc<=0, opcode<=0（SET_PC 之后用）
    input [7:0]	      din, wait_signals,
    input [2:0]	      wait_sig_num,
    output wire [31:0] ctrl_signal,
    output reg [7:0]  opcode,
    output reg [11:0] mpc //微地址指针
   );
   parameter mcode_size = (1 << 10),
	     oem_size = (1<<8);
      
   //为了适应使用的FPGA BRAM最多512word/32bit(9位地址宽度)
   reg [31:0] mcode [0 : mcode_size - 1];

   //其实只会使用其中的低11位
   reg [15:0] opcode_entries_map [0 : oem_size - 1];

   //把mpc优化为可预设的计数器避免进行两次查表:
   reg [11:0] entry = 0;

   //固定延迟而不是组合逻辑读,便于映射到bram
   always@(posedge clk) 
     if (ce)      entry <= opcode_entries_map[din][11:0];
     
   //见取指令公操作的微码源代码
   reg	       get_instr_opcode;
   always@(posedge clk)
     if(rst) get_instr_opcode <= 0;
     else if (ce) get_instr_opcode <= mpc == 3;
   
   localparam wtype_nowait    = 0,
	      wtype_bus_ready = 1,
	      wtype_bus_done  = 2,
	      wtype_alu_done  = 3,
	      wtype_stop      = 7;
   
   always@(negedge clk) begin 
      if(rst)	mpc <= 0;
      else if (ce) begin
      if(dbg_mcrst || !nrst)	mpc <= 0;
      else if(get_instr_opcode)	mpc <= entry;
      else
	case (wait_sig_num)
	  default        : ;
	  wtype_stop     : ;
	  wtype_bus_ready: 
	    if(wait_signals[wtype_bus_ready])
	      mpc <= mpc + 1;
	  wtype_bus_done : 
	    if(wait_signals[wtype_bus_done]) 
	      mpc <= mpc + 1;
	  wtype_alu_done : 
	    if(wait_signals[wtype_alu_done]) 
	      mpc <= mpc + 1;
	  wtype_nowait   : mpc <= mpc + 1;
	endcase // case (wait_sig_num)
      end
   end 
   
   //opcode
   always@(posedge clk)
     //主动重置或者被动重置而且不在取指令结束阶段
     if(rst)
       opcode = 0;
     else if (ce) begin
       if(dbg_mcrst || (!nrst && !get_instr_opcode))
         opcode = 0;
       else if(get_instr_opcode)
         opcode = din;
     end

`ifdef test // step仅仅作为一个debug信号存在
   wire [11:0] step = mpc - opcode_entries_map[opcode];
   integer     i;
`endif
   // 控制信号生成逻辑
   //
   //   ⚠ 这里刻意**不写**成 `ctrl_signal <= mcode[mpc]` 那种形式。
   //
   //   原来写的是"组合读 ROM + posedge 寄存器"（异步读）。综合器为了在 posedge
   //   之前把数据准备好，会把 mcode 映射成"用 **~clk** 采样的 BSRAM"；而 mpc 本身是
   //   `negedge clk` 更新的 —— ROM 采样沿和地址变化沿重合。nextpnr 把这条路径当
   //   跨时钟 hold 检查，2026-11-08 实测报 3 条 mcode.AD* 的 hold 违约；换个工具/
   //   布局，采样到的是新地址还是上一拍地址就不确定了。
   //
   //   改成**标准同步读**：mpc 在 negedge 更新，到 posedge 时已稳定半个周期，
   //   BSRAM 直接用 posedge clk 采样地址（CE = ce），既没有跨时钟域也没有同沿竞争。
   //   逐拍语义与原来一致：posedge 采到的仍是"posedge 时刻的 mpc"对应的微码字。
   //
   //   注意两处细节：
   //   * ctrl_signal 从寄存器变成了组合输出（那 32 个 FF 由 BSRAM 的输出寄存器取代）；
   //   * interrupt_pending 也打一拍（且只在 ce=1 时更新）再进 mux —— 保持原来
   //     "posedge 采样、整拍保持不变"的语义，避免中断在拍中间改变控制字。
   //   * rst 是长保持电平（顶层由 rst_cnt 在时钟沿上撤销），组合清零不改行为。
   reg [31:0] mcode_q;		// BSRAM 输出寄存器（地址在 posedge 采样）
   reg	       intr_q;

   always@(posedge clk)
     if (ce)
       mcode_q <= mcode[mpc];

   always@(posedge clk)
     if (ce)
       intr_q <= interrupt_pending;

   assign ctrl_signal = rst  ? 32'h0 :
			intr_q ? 32'h00002003 :
			         mcode_q;
   
   initial begin
	 $display("loading mcode");
	 $readmemh("./data/mcode_init.hex", mcode);
	 $display("loading mcode entries");
	 $readmemh("./data/oem.hex", opcode_entries_map);
   end // initial begin
   
endmodule
