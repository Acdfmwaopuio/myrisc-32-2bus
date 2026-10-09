module regf#
  (
   parameter data_msb = 32,
   parameter regA_msb = 16,
   
   parameter data_msb_pos = data_msb - 1,
   parameter regA_msb_pos = regA_msb - 1,
   parameter regA_bitwide = $clog2(regA_msb),
   parameter regA_bitwide_msb_pos = regA_bitwide - 1    
   )
   //IO端口定义
   (
     input			    clk,
     input			    rst,
     // 时钟使能（P3）。写口是被 ce 门住的。
     input			    ce,
     
     input [regA_bitwide_msb_pos:0] wa,	     // 写地址
     input [data_msb_pos:0]	    wd,	     // 写入数据
     input			    we,	     // 写使能
   
     input [regA_bitwide_msb_pos:0] ra1,     // 读地址1
     input [regA_bitwide_msb_pos:0] ra2,     // 读地址2

     output [data_msb_pos:0]	    rd1,
     output [data_msb_pos:0]	    rd2,
    //debug
     input [regA_bitwide_msb_pos:0] regA,
     // 调试器正在看寄存器堆：把端口 A 的地址让给 regA（停机期间 CPU 不用 rd1）
     input			    dbg_sel,
     output [data_msb_pos:0]	    regV
   );

   parameter	 r0_addr = 0;
   parameter	 r0_value = 0;

   // ==========================================================================
   // 寄存器堆 —— 双口 BSRAM 版（2026-10-09）
   //
   // 为什么改：
   //   原来 `reg [31:0] regs [1:15]` + 3 个**组合**读口，yosys 按 lutrams.txt
   //   的规则（`port ar "R" {}` 异步读）推断成 24 个 RAM16SDP4。而一个
   //   RAM16SDP4 在硅片上要占掉一整个 SLICE（RAM bel + LUT0..LUT3，实测
   //   pico_dbg_pnr.json 里 24 个 cell 全部与自己的 4 个 LUT4 同 X/Y），
   //   nextpnr 于是在 71% LUT 利用率下报
   //   `Unable to find legal placement for cell ... of type 'RAM16SDP4'`。
   //
   // 怎么改：
   //   换成 BSRAM。brams.txt 里 `$__GOWIN_DP_` 的读口是 `srsw`（同步读写、
   //   一个口一个地址），所以这里必须做到三件事：
   //
   //   1. **读口打一拍**（`rd1_r <= regs[...]`）。BSRAM 的读天生是同步的，
   //      异步读反而匹配不上 `srsw`。副作用：读数据比地址晚一拍 ——
   //      微码在 b3（IR 早就写好了）就把地址摆上，body0 取数据，正好白拿，
   //      但 `dbg.v` 的 P_RREG / P_STRMR / P_WRR 必须各多等一拍。
   //   2. **数组含地址 0**（`regs [0:15]`），0 号条目永不写入因而恒 0。
   //      原来那句 `assign rd = (ra==0) ? 0 : regs[ra]` 会在读通路里插一个
   //      mux；对同步读口来说那个 mux 必须用**上一拍**的地址才对得上，
   //      不如直接开一个真条目。
   //   3. **端口 A 的读写共用同一个地址表达式**（`portA_addr`）。
   //      Gowin 的 DP 只有两个口，而 16:1 的地址 mux 是写在 regf 外面的：
   //      `we_int` 有效时它就是写地址，否则是读地址。写和读从来不在同一拍
   //      需要各自不同的地址（微码是先读后写），所以这个 mux 是安全的。
   //      但它在**写脉冲之后的下一拍**会让 rd1_r 变成 regs[wa] —— 微码不要
   //      在紧跟着写的那一拍用 rd1 就行。
   //
   // 代价 / 收益：
   //   - RAM16SDP4 24 → 0，释放 24 个整 SLICE（约 192 个 LUT 位 + 144 个 DFF 位）
   //   - 占 2 个 BSRAM（32 位宽要拆成 18+14 两片）；全片 46 个，现用 26 个
   //   - 读口多了 2×32 个 DFF，且 rd1/rd2 各晚一拍
   // ==========================================================================

   reg [data_msb_pos:0]	 regs [0:regA_msb_pos];  // 0..15，0 号恒为 0

   initial begin : regs_init
      integer i;
      for (i = 0; i <= regA_msb_pos; i = i + 1)
	regs[i] = {data_msb{1'b0}};
   end

   // 有效写脉冲。地址 0 不写 —— 0 号条目就靠这个恒为 0。
   wire we_int = ce & we & (wa != 0);

   // 端口 A 的地址：调试器优先，其次写，最后才是 CPU 的读地址。
   wire [regA_bitwide_msb_pos:0] ra1_eff    = dbg_sel ? regA : ra1;
   wire [regA_bitwide_msb_pos:0] portA_addr = we_int  ? wa   : ra1_eff;

   // 端口 A（读1 + 写）与端口 B（读2），两个同步口 —— 读数据晚一拍。
   reg [data_msb_pos:0]	 rd1_r, rd2_r;

   always @(posedge clk) begin
      if (we_int) regs[portA_addr] <= wd;
      rd1_r <= regs[portA_addr];
      rd2_r <= regs[ra2];
   end

   assign rd1  = rd1_r;
   assign rd2  = rd2_r;

   // 调试口复用端口 A 的读数据（停机时 rd1 没人用）。
   assign regV = rd1_r;

`ifdef test
   //通过rst同步清空寄存器
   task reset_regs;
      integer i;  
      for (i = 0; i <= regA_msb_pos; i = i + 1)
	regs[i] = 0;
   endtask // reset_regs      
   always @ (negedge clk) if(rst) reset_regs();     
`endif

endmodule
