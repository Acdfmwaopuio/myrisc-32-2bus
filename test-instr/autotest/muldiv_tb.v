//=============================================================================
// muldiv_tb.v -- 乘除法单独测试台（配合 muldiv.asm）
//
// 用法：用同目录 run_muldiv.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 工作方式：
//   1. 上电前把 muldiv.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，固定跑 CYCLES 拍（默认 3000，可 +cycles= 覆盖）。
//   3. 直接读寄存器堆 soc.cu.rf.u_ram.mem[3..8]，与 expected[] 比对。
//      —— 不走内存/不依赖 sw，也不依赖程序能自旋，尽量少引入干扰。
//
// 波形：+vcd= 指定路径（run_muldiv.sh 传 build/muldiv.vcd），只导关键信号。
//
// 输出：
//   每条:  "  PASS  <name>  r<N> got=0x... [exp=0x...]"
//   汇总:  "MULDIV SUMMARY: <pass>/6 PASS, <fail> FAIL"
//   结论:  "MULDIV RESULT: PASS" 或 "MULDIV RESULT: FAIL (...)"
//   run_muldiv.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module muldiv_tb;

   localparam N = 6;
   localparam integer CYCLES_DEF = 3000;   // 程序很短，跑这些拍足够

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc, cycles;
   integer         npass, nfail;
   reg [31:0]      expected [0:N-1];
   reg [8*24-1:0]  names    [0:N-1];
   reg [3:0]       regno    [0:N-1];
   reg [31:0]      got;

   // ---- 期望值（必须与 muldiv.asm 一致）----
   initial begin
      names[0]="muliu"; regno[0]=4'd3; expected[0]=32'd120;  // 20 * 6
      names[1]="diviu"; regno[1]=4'd4; expected[1]=32'd3;    // 20 / 6
      names[2]="remiu"; regno[2]=4'd5; expected[2]=32'd2;    // 20 % 6
      names[3]="mulu";  regno[3]=4'd6; expected[3]=32'd120;  // 20 * 6
      names[4]="divu";  regno[4]=4'd7; expected[4]=32'd3;    // 20 / 6
      names[5]="remu";  regno[5]=4'd8; expected[5]=32'd2;    // 20 % 6
   end

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "muldiv.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "muldiv.hex";
      #1;
      // block0 只有 16K = 4096 字（doc/dma-design.md §3）
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0;
      nfail = 0;
      if (!$value$plusargs("cycles=%d", cycles))
        cycles = CYCLES_DEF;

      $display("=== muldiv: 乘除法单独测试 (6 条，各一次) ===");
      $display("    输入 r1=20 r2=6, 固定跑 %0d 拍后读寄存器堆", cycles);

      wait (rst == 0);
      repeat (cycles) @(posedge clk);

      for (i = 0; i < N; i = i + 1) begin
         got = soc.cu.rf.u_ram.mem[regno[i]];
         if (got === expected[i]) begin
            npass = npass + 1;
            $display("  PASS  %-6s r%0d got=0x%08X", names[i], regno[i], got);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-6s r%0d got=0x%08X exp=0x%08X",
                     names[i], regno[i], got, expected[i]);
         end
      end

      $display("MULDIV SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("MULDIV RESULT: PASS");
      else
        $display("MULDIV RESULT: FAIL (%0d/%0d 条不符)", nfail, N);
      $finish;
   end

endmodule
