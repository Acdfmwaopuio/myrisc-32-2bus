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
     // DM 正在读寄存器堆：把端口 A 的地址让给 regA
     input			    dbg_sel,
     output [data_msb_pos:0]	    regV
   );

   parameter	 r0_addr = 0;
   parameter	 r0_value = 0;

   // ==========================================================================
   // 寄存器堆 —— 双口 BSRAM（2026-10-09）
   //
   // 存储本体在 rf_dp_ram.v（独立的、可单独综合的模块）。这里只做三件事：
   // 地址 mux、写使能、把读结果引出来。
   //
   // 为什么换：原来 `reg [31:0] regs [1:15]` + 3 个**组合**读口，yosys 按
   //   lutrams.txt 的 `port ar "R" {}` 推断成 24 个 RAM16SDP4。而一个
   //   RAM16SDP4 在硅片上要占掉一整个 SLICE（RAM bel + LUT0..LUT3，实测
   //   pico_dbg_pnr.json 里 24 个 cell 全部与自己的 4 个 LUT4 同 X/Y），
   //   nextpnr 于是在 71% LUT 利用率下报
   //   `Unable to find legal placement for cell ... of type 'RAM16SDP4'`。
   //
   // ⚠ 光"把读打一拍"**不足以**落 BSRAM：yosys 的 memory_libmap 面对 16 深
   //   × 32 位的小存储，自动挑的是分布式 RAM（cost 4 vs 128），得靠
   //   rf_dp_ram.v 里那个 `(* ram_style = "block" *)` 强制。
   //
   // 三件事必须同时成立（细节见 rf_dp_ram.v 顶部）：
   //   1. 读口是同步的（BSRAM 的读就是同步的）；
   //   2. 数组含地址 0，且 0 号永不写入因而恒 0 —— 这样读通路里没有
   //      `(ra==0)?0:` 那个 mux（对同步读口来说它还得配上一拍的地址才对得上）；
   //   3. **端口 A 的读写共用同一个地址**（`portA_addr`）。Gowin 的 DP 只有
   //      两个口，一个口只有一根地址线。写和读从来不在同一拍需要各自的地址
   //      （微码是先读后写），所以这个 mux 是安全的。
   //
   // 代价 / 收益：
   //   - RAM16SDP4 24 → 0，释放 24 个整 SLICE（约 192 个 LUT 位 + 144 个 DFF 位）
   //   - 占 2 个 BSRAM（32 位宽要拆成 18+14 两片）；全片 46 个，本用 26 个
   //   - 读数据晚一拍。微码不用改：地址取自 IR，IR 在取指 b1 就写好了，
   //     BSRAM 在 b3→body0 那个沿上锁存 id_rs1，body0 拿到的正好是新指令的值。
   //     但 dbg.v 的 RREG / WREG 回读 / REGDMP 各要多等一拍（见 dbg.v）。
   //   - 写完的下一拍 rd1 会变成 regs[wa]，微码不要在紧跟着写的那一拍用 rd1。
   // ==========================================================================

   // 有效写脉冲。地址 0 不写 —— 0 号条目就靠这个恒为 0。
   wire we_int = ce & we & (wa != 0);

   // 端口 A 的地址：调试器优先，其次写，最后才是 CPU 的读地址。
   wire [regA_bitwide_msb_pos:0] ra1_eff    = dbg_sel ? regA : ra1;
   wire [regA_bitwide_msb_pos:0] portA_addr = we_int  ? wa   : ra1_eff;

   rf_dp_ram #(
	       .DW (data_msb),
	       .AW (regA_bitwide)
	       ) u_ram (
			.clk    (clk),
			.we     (we_int),
			.addr_a (portA_addr),
			.wd     (wd),
			.addr_b (ra2),
			.rda    (rd1),
			.rdb    (rd2)
			);

   // 调试口复用端口 A 的读数据（DM 读寄存器堆时 rd1 没人用）。
   assign regV = rd1;

`ifdef test
   // 仿真专用：让 rst 也清寄存器堆。
   //   真实 BSRAM 上电后不会被 rst 清零（只能靠 INIT 参数），但 tb 是按
   //   "复位后寄存器全 0"写的，这里保持旧行为不变。
   task reset_regs;
      integer i;  
      for (i = 0; i <= regA_msb_pos; i = i + 1)
	u_ram.mem[i] = 0;
   endtask // reset_regs      
   always @ (negedge clk) if(rst) reset_regs();     
`endif

endmodule
