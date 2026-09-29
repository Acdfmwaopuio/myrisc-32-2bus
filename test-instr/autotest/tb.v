//=============================================================================
// tb.v -- I/R 型指令微码回归测试台（配合 test_ir.asm）
//
// 用法：不要单独跑 vvp，用同目录的 run.sh（它会汇编 + 编译 + 从仓库根运行）。
//   原因：mcode_ctrl_v2.v 用相对路径 ./data/mcode_init.hex 载入微码，
//         vvp 必须从仓库根执行；run.sh 已经处理。
//
// 波形：导出到 +vcd= 指定的路径（run.sh 传 build/autotest.vcd）。
//       只导关键信号（PC / 微码控制器 / IR / 译码 / ALU / 寄存器写口 / 总线），
//       故意不导 64KB SRAM 和微码 BRAM，否则 VCD 会非常大。
//
// 工作方式（**不使用 sw/lw/分支**，避免未修改的指令干扰）：
//   1. 上电前把 test_ir.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，读**寄存器堆**：
//        r15 == 0xAA（marker A）时抓 r3..r14（12 条结果）
//        r15 == 0xBB（marker B）时抓 r3..r9 （7 条结果）
//   3. 与 expected[] 比对。
//
// 输出：
//   每条:  "  PASS  <name>  r<N> got=0x... [exp=0x...]"
//   汇总:  "AUTOTEST SUMMARY: <pass>/19 PASS, <fail> FAIL"
//   结论:  "AUTOTEST RESULT: PASS" 或 "AUTOTEST RESULT: FAIL (...)"
//   run.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module autotest_tb;

   localparam integer N     = 19;
   localparam integer NPHA  = 12;                 // Phase A 条数（Phase B 为 N-NPHA）
   localparam [31:0]  MARK_A = 32'h000000AA;      // r15 的 marker A
   localparam [31:0]  MARK_B = 32'h000000BB;      // r15 的 marker B
   localparam integer MAXC   = 50000;             // 超时周期数

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc, rn;
   integer         npass, nfail;
   reg [31:0]      expected [0:N-1];
   reg [8*24-1:0]  names    [0:N-1];
   reg [31:0]      got      [0:N-1];

   // ---- 期望值（必须与 test_ir.asm 一致）----
   initial begin
      names[0]="shli";  names[1]="roli";  names[2]="subi";  names[3]="muliu";
      names[4]="diviu"; names[5]="remiu"; names[6]="add";   names[7]="cmp";
      names[8]="and";   names[9]="or";    names[10]="shl";  names[11]="rol";
      names[12]="sub";  names[13]="xor";  names[14]="cmpu"; names[15]="mulu";
      names[16]="divu"; names[17]="remu"; names[18]="not";

      expected[0]  = 32'd40;          // shli  r1<<2
      expected[1]  = 32'd40;          // roli  rotl(r1,2)
      expected[2]  = 32'd6;           // subi  r1-4
      expected[3]  = 32'd30;          // muliu r1*3
      expected[4]  = 32'd3;           // diviu r1/3
      expected[5]  = 32'd1;           // remiu r1%3
      expected[6]  = 32'd13;          // add   r1+r2
      expected[7]  = 32'd1;           // cmp   10 > 3 -> 1
      expected[8]  = 32'd2;           // and   r1&r2
      expected[9]  = 32'd11;          // or    r1|r2
      expected[10] = 32'd80;          // shl   r1<<r2
      expected[11] = 32'd80;          // rol   rotl(r1,r2)
      expected[12] = 32'd7;           // sub   r1-r2
      expected[13] = 32'd9;           // xor   r1^r2
      expected[14] = 32'hFFFFFFFF;    // cmpu  3 < 10 (unsigned)
      expected[15] = 32'd30;          // mulu  r1*r2
      expected[16] = 32'd3;           // divu  r1/r2
      expected[17] = 32'd1;           // remu  r1%r2
      expected[18] = 32'hFFFFFFF5;    // not   ~r1
   end

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "autotest.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         autotest_tb.clk, autotest_tb.rst,
         // 取指 / 微码控制
         autotest_tb.soc.cu.pc_pointing,
         autotest_tb.soc.cu.mc_mpc,
         autotest_tb.soc.cu.mc_opcode,
         autotest_tb.soc.cu.mc_ctrl_signal,
         // IR / 译码
         autotest_tb.soc.cu.ir_instruct_out,
         autotest_tb.soc.cu.id_opcode,
         // ALU
         autotest_tb.soc.cu.alu_operate,
         autotest_tb.soc.cu.alu_done,
         autotest_tb.soc.cu.alu_res_comb,
         autotest_tb.soc.cu.au.result,
         // 寄存器堆写口
         autotest_tb.soc.cu.rf.we,
         autotest_tb.soc.cu.rf.wa,
         autotest_tb.soc.cu.rf.wd);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "test_ir.hex";
      #1;
      for (k = 0; k < 65536; k = k + 1)
        soc.mem.sram.data[k] = 8'h00;
      $readmemh(hexpath, soc.mem.sram.data, 0, 65535);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0;
      nfail = 0;
      cyc   = 0;

      $display("=== autotest: I/R 指令微码回归 (19 条, 只读寄存器堆) ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      // ---- Phase A：等 r15 == 0xAA，抓 r3..r14 ----
      while ((soc.cu.rf.regs[15] !== MARK_A) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (Phase A 未在 %0d 拍内出现 marker 0xAA)", MAXC);
         $display("AUTOTEST SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("AUTOTEST RESULT: FAIL (timeout waiting marker A)");
         $finish;
      end
      for (i = 0; i < NPHA; i = i + 1)
        got[i] = soc.cu.rf.regs[3 + i];
      $display("    marker A (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.regs[15], cyc);

      // ---- Phase B：等 r15 == 0xBB，抓 r3..r9 ----
      while ((soc.cu.rf.regs[15] !== MARK_B) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (Phase B 未在 %0d 拍内出现 marker 0xBB)", MAXC);
         $display("AUTOTEST SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("AUTOTEST RESULT: FAIL (timeout waiting marker B)");
         $finish;
      end
      for (i = 0; i < N - NPHA; i = i + 1)
        got[NPHA + i] = soc.cu.rf.regs[3 + i];
      $display("    marker B (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.regs[15], cyc);

      // ---- 比对 ----
      for (i = 0; i < N; i = i + 1) begin
         rn = (i < NPHA) ? (3 + i) : (3 + (i - NPHA));
         if (got[i] === expected[i]) begin
            npass = npass + 1;
            $display("  PASS  %-6s r%0d got=0x%08X", names[i], rn, got[i]);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-6s r%0d got=0x%08X exp=0x%08X",
                     names[i], rn, got[i], expected[i]);
         end
      end

      $display("AUTOTEST SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("AUTOTEST RESULT: PASS");
      else
        $display("AUTOTEST RESULT: FAIL (%0d/%0d 条不符)", nfail, N);
      $finish;
   end

endmodule
