module regf#
  (
   parameter data_msb = 32,
   parameter regA_msb = 16,
   // 上下文（= 寄存器组）个数。物理上是"一根地址线复制出来的维度"，
   //   见下面「上下文维度」那一节。32 组 × 16 个 = 512 行，正好是一块
   //   SDPX9B 在 32/36 位宽下能装下的全部（9 根地址线）。
   parameter ctx_msb  = 32,
   
   parameter data_msb_pos = data_msb - 1,
   parameter regA_msb_pos = regA_msb - 1,
   parameter regA_bitwide = $clog2(regA_msb),
   parameter regA_bitwide_msb_pos = regA_bitwide - 1,
   parameter ctx_bitwide = $clog2(ctx_msb),
   parameter ctx_bitwide_msb_pos = ctx_bitwide - 1,
   // BSRAM 地址 = {组号, 寄存器号}。0 号条目（每个组）恒 0，判 0 只看低半段。
   parameter addr_bitwide = regA_bitwide + ctx_bitwide
   )
   //IO端口定义
   (
     input			    clk,
     input			    rst,
     // 时钟使能（P3）。写口是被 ce 门住的。
     input			    ce,

     // 当前上下文（寄存器组）号。**本版恒为 0** —— 还没有任何指令/调试口
     //   能写它，见文件头「上下文维度」。
     input [ctx_bitwide_msb_pos:0]  ctx,
     
     input [regA_bitwide_msb_pos:0] wa,	     // 写地址（组内寄存器号）
     input [data_msb_pos:0]	    wd,	     // 写入数据
     input			    we,	     // 写使能
   
     input [regA_bitwide_msb_pos:0] ra1,     // 读地址1（组内寄存器号）
     input [regA_bitwide_msb_pos:0] ra2,     // 读地址2（组内寄存器号）

     output [data_msb_pos:0]	    rd1,
     output [data_msb_pos:0]	    rd2,
    //debug
     input [regA_bitwide_msb_pos:0] regA,
     // DM 正在读寄存器堆：把端口 A 的地址让给 {dbg_ctx, regA}
     input			    dbg_sel,
     input [ctx_bitwide_msb_pos:0]  dbg_ctx,
     output [data_msb_pos:0]	    regV
   );

   parameter	 r0_addr = 0;
   parameter	 r0_value = 0;

   // ==========================================================================
   // 寄存器堆 —— 2 读 1 写，落 BSRAM（2026-10-09）
   //
   // 存储本体在 rf_ram_2r1w.v（独立的、可单独综合的模块）。这里只做三件事：
   // 读地址 mux、写使能、把读结果引出来。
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
   //   rf_ram_2r1w.v 里那个 `(* ram_style = "block" *)` 强制。
   //
   // 三件事（细节见 rf_ram_2r1w.v 顶部）：
   //   1. 读口是同步的（BSRAM 的读就是同步的）；
   //   2. 数组含地址 0，且 0 号永不写入因而恒 0 —— 这样读通路里没有
   //      `(ra==0)?0:` 那个 mux（对同步读口来说它还得配上一拍的地址才对得上）；
   //   3. 读地址与写地址**各自独立**。硬件的 SDP 口就是两根线，不需要共址；
   //      旧版强行共址（`portA_addr = we_int ? wa : ra1`）反而造出
   //      "写完紧接着读 rd1 会拿到 mem[wd]"的坑。实测证明共址对综合结果
   //      毫无影响（yosys 一律按 SDP 映射），纯粹是白加的负担。
   //
   // 代价 / 收益：
   //   - RAM16SDP4 24 → 0，释放 24 个整 SLICE（约 192 个 LUT 位 + 144 个 DFF 位）
   //   - 占 2 个 SDPX9B（每个 36 位口，装 32 位；2 个读口 ⇒ 数组复制 2 份、
   //     写口广播）。全片 46 个 BSRAM，本设计另用 26 个（主 RAM 与微码）
   //   - 读数据晚一拍。微码不用改：地址取自 IR，IR 在取指 b1 就写好了，
   //     BSRAM 在 b3→body0 那个沿上锁存 id_rs1，body0 拿到的正好是新指令的值。
   //     但 dbg.v 的 RREG / WREG 回读 / REGDMP 各要多等一拍（见 dbg.v）。
   // ==========================================================================
   // ==========================================================================
   // 上下文维度（寄存器组）
   //
   // 背景：一块 SDPX9B 是 18 Kbit，在 32/36 位宽下是 **512 行 × 9 根地址线**。
   //   而本模块原来只有 `regA_msb = 16` 行 —— 也就是只用了 4 根，
   //   白扔 5 根（32 倍）。所以"多 32 个寄存器组"是**零 BSRAM 代价**的：
   //   还是 2 块（两个读口各复制一份），一行阵列都不用加。
   //
   // 形状：地址直接拼成 `{ctx, 寄存器号}`，**不是 mux** —— ctx 那几根线
   //   直接来自 ctx 输入，地址通路上一个 LUT 都没多。唯一新增的 mux 是
   //   调试口的 `dbg_ctx` 覆盖（让 DM 能去看别的组，而不是只能看当前组）。
   //
   // 谁来驱动 `ctx`：cpu_2bus_ver.v 的 `ctx_r` —— 它就是 **CSR 0 = CTX**，
   //   由 `csrrw rd, rs1, rs2, offset` 写（见那边的「CSR 文件」）。所以这个
   //   阵列现在真的会用到 512 行，不再是会被常量传播掉的预留接口。
   //
   // ⚠ 0 号条目必须**每个组**都恒 0：所以"不写 0 号"的判据只看低半段的
   //   寄存器号 `wa`，**不能**看拼完的 `waddr` —— 否则组 1 的 r0 会被写进去，
   //   而 r0 恒 0 是整条数据通路（跳转、比较、`li`…）的前提。
   //
   // ⚠ 上电落在哪个组由 cpu 的 `ctx_r` 复位值（0）保证。
   // ==========================================================================

   // 有效写脉冲。**只看组内寄存器号**：0 号条目靠这个在每个组里都恒为 0。
   wire we_int = ce & we & (wa != 0);

   wire [addr_bitwide-1:0] waddr = {ctx, wa};

   // 读地址 1：调试器优先，否则 CPU 的 rs1。
   //   ⚠ 这里**不再**和写地址共用一根线。旧版为了迎合"端口 A 读写共址"的
   //   DP 形状写成 `portA_addr = we_int ? wa : ra1_eff`，结果写脉冲那一拍
   //   读数寄存器锁存的是 mem[wa] 而不是 mem[rs1] —— 下一拍 rd1 就是错的，
   //   逼着微码 20-jalr 插了一拍空拍躲它。实测（/tmp/sdpexp）证明那个 mux
   //   对综合结果毫无影响：yosys 一律按 SDP 映射，读地址本来就是独立的一根线。
   //
   //   组号：CPU 用 ctx，调试器用 dbg_ctx（DM 想查哪个组就查哪个组）。
   wire [regA_bitwide_msb_pos:0] ra1_eff = dbg_sel ? regA : ra1;
   wire [addr_bitwide-1:0]       raddr1  = {dbg_sel ? dbg_ctx : ctx, ra1_eff};

   wire [addr_bitwide-1:0]       raddr2  = {ctx, ra2};

   rf_ram_2r1w #(
	       .DW (data_msb),
	       .AW (addr_bitwide)
	       ) u_ram (
			.clk    (clk),
			.we     (we_int),
			.waddr  (waddr),
			.wdata  (wd),
			.raddr1 (raddr1),
			.raddr2 (raddr2),
			.rdata1 (rd1),
			.rdata2 (rd2)
			);

   // 调试口复用读口 1（DM 读寄存器堆时 rd1 没人用）。
   assign regV = rd1;

`ifdef test
   // 仿真专用：让 rst 也清寄存器堆。
   //   真实 BSRAM 上电后不会被 rst 清零（只能靠 INIT 参数），但 tb 是按
   //   "复位后寄存器全 0"写的，这里保持旧行为不变。
   //   ⚠ 必须清**整块**（含所有组）。漏了的话现象是"复位后切到某个没用过的
   //   组会读到上次的垃圾值"，只在多线程下才暴露，极难查。
   task reset_regs;
      integer i;  
      for (i = 0; i < (1 << addr_bitwide); i = i + 1)
	u_ram.mem[i] = 0;
   endtask // reset_regs      
   always @ (negedge clk) if(rst) reset_regs();     
`endif

endmodule
