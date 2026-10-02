module mcode_ctrl_v2 //采用可压缩的索引驱动的微程序控制器
  (
    input	      clk, rst, nrst, interrupt_pending,
    input	      ce,          // 时钟使能（P3）：0 = 冻结整个微码控制器
    input	      dbg_mcrst,   // 调试复位微码时序：mpc<=0, opcode<=0（SET_PC 之后用）
    input [7:0]	      din, wait_signals,
    input [2:0]	      wait_sig_num,
    output reg [31:0] ctrl_signal = 0,
    output reg [7:0]  opcode,
    output wire [11:0] mpc //微地址指针
   );
   parameter mcode_size = (1 << 10),
	     oem_size = (1<<8);
      
   //为了适应使用的FPGA BRAM最多512word/32bit(9位地址宽度)
   reg [31:0] mcode [0 : mcode_size - 1];

   //其实只会使用其中的低11位
   reg [15:0] opcode_entries_map [0 : oem_size - 1];

   //把mpc优化为可预设的计数器避免进行两次查表:
   reg [11:0] entry = 0;
   reg [11:0] mpc_r = 0;   // 微地址指针（当前控制字对应的地址；对外的 mpc = mpc_next）

   //固定延迟而不是组合逻辑读,便于映射到bram
   always@(posedge clk) 
     if (ce)      entry <= opcode_entries_map[din][11:0];
     
   //见取指令公操作的微码源代码
   // ⚠ 实验改动：原来是 posedge 寄存器，这里改成**组合**。
   //   单沿化之后 mpc 与 ctrl_signal 在同一个沿更新，"mpc==4 那一拍"必须靠组合
   //   判断，才能和 mpc_next 的计算在同一拍对齐（详见下面那段说明）。
   wire	       get_instr_opcode = (mpc_r == 12'd4);
   
   localparam wtype_nowait    = 0,
	      wtype_bus_ready = 1,
	      wtype_bus_done  = 2,
	      wtype_alu_done  = 3,
	      wtype_stop      = 7;
   
   //========================================================================
   // 单沿化实验：mpc 也搬到 posedge
   //
   // 原来：ctrl_signal 在 posedge 锁存 mcode[mpc]，而 mpc 在 negedge 推进 —— 两沿分工，
   //   目的是让 ctrl_signal 读到一个**稳定**的 mpc（避免同沿竞争）。代价是
   //   "数据(posedge) -> PC(negedge)" 这类跨沿路径只拿到**半个时钟周期**。
   //
   // 现在：mpc 也放 posedge，但 ctrl_signal 锁存的是**下一步微地址** mpc_next 对应的
   //   控制字。于是"本周期可见的 mpc"与"本周期生效的控制字"仍然对齐 ——
   //   等于把原来"前半周期对齐"那个状态延长到整个周期。
   //   BSRAM 保留：mcode 仍是"沿上采地址、片上寄存输出"。
   //
   // ⚠ 对外的 `mpc` 端口改成组合输出 **mpc_next**（而不是内部寄存器 mpc_r）。
   //   原因：原来 mpc 在 negedge 推进，所以 posedge 时看到的 mc_mpc 是"**下一步**微地址"。
   //   cpu_2bus_ver.v 的 `mc_mpc == 0` / `== 3`、dbg.v 的停机判据 `dbg_mpc == 4`
   //   都是按这个语义写的。内部寄存器改成"当前控制字的地址"之后，对外必须仍然
   //   报"下一步"，否则停机点会整体错开一级（实测：dbg-sim 5 项 FAIL）。
   //========================================================================
   reg mpc_adv;
   always @(*) begin
      mpc_adv = 1'b0;
      case (wait_sig_num)
        default        : ;
        wtype_stop     : ;
        wtype_bus_ready: mpc_adv = wait_signals[wtype_bus_ready];
        wtype_bus_done : mpc_adv = wait_signals[wtype_bus_done];
        wtype_alu_done : mpc_adv = wait_signals[wtype_alu_done];
        wtype_nowait   : mpc_adv = 1'b1;
      endcase
   end

   wire [11:0] mpc_next = get_instr_opcode ? entry
                        : mpc_adv          ? (mpc_r + 12'd1)
                        :                    mpc_r;
   wire [11:0] mpc_load = (dbg_mcrst || !nrst) ? 12'd0 : mpc_next;

   always@(posedge clk) begin
      if(rst)	mpc_r <= 0;
      else if (ce) mpc_r <= mpc_load;
   end
   assign mpc = mpc_next;   // 对外仍是"下一步微地址"，保持与原两沿方案一致的语义
   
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
   //控制信号生成逻辑
   
   always@(posedge clk)
     if(rst)
       ctrl_signal = 0;
     else if (ce) begin
       if(interrupt_pending)
         ctrl_signal = 32'h00002003;
       else		   
         ctrl_signal = mcode[mpc_load];   // 实验：锁存"下一步"的微码，与 mpc 对齐
     end
   
   initial begin
	 $display("loading mcode");
	 $readmemh("./data/mcode_init.hex", mcode);
	 $display("loading mcode entries");
	 $readmemh("./data/oem.hex", opcode_entries_map);
   end // initial begin
   
endmodule
