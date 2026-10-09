//=============================================================================
// br_tb.v -- 6 条条件分支单独测试台（配合 br.asm）
//
// 用法：用同目录 run_br.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 工作方式：
//   1. 上电前把 br.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，等 r15 == 0xAA（br.asm 末尾写的 marker）。
//   3. **无论是否等到 marker 都全量采样**：分支一坏流程就乱跑，
//      超时本身就是证据，直接读寄存器堆 r3..r14（顺序对应 12 个检查点）。
//
// 三种结局可直接判读：
//   期望值      -> 正确
//   0x00000BAD  -> 走错分支（该跳没跳 / 不该跳却跳了）
//   0x00000000  -> 整段被跳过（目标 PC 算错）
//
// 波形：+vcd= 指定路径（run_br.sh 传 build/br.vcd），只导关键信号。
//
// 输出：
//   每条:  "  PASS  <name> r<N> got=0x... [exp=0x...]"
//   汇总:  "BR SUMMARY: <pass>/12 PASS, <fail> FAIL"
//   结论:  "BR RESULT: PASS" 或 "BR RESULT: FAIL (...)"
//   run_br.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module br_tb;

   localparam integer N     = 12;
   localparam [31:0]  MARK  = 32'h000000AA;
   localparam [31:0]  SENT  = 32'h00000BAD;   // 走错分支的哨兵值
   localparam integer MAXC  = 20000;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc, rn;
   integer         npass, nfail;
   integer         timed_out;
   reg [31:0]      expected [0:N-1];
   reg [8*24-1:0]  names    [0:N-1];
   reg [31:0]      got      [0:N-1];

   // ---- 期望值（必须与 br.asm 顶部的期望值表一致）----
   initial begin
      names[0] ="beq.T";   names[1] ="beq.N";
      names[2] ="bneq.T";  names[3] ="bneq.N";
      names[4] ="bgt.T";   names[5] ="bgt.N";
      names[6] ="blt.T";   names[7] ="blt.N";
      names[8] ="bge.T";   names[9] ="bge.N";
      names[10]="ble.T";   names[11]="ble.N";

      expected[0]  = 32'h000000A1;   // beq  5==5  跳
      expected[1]  = 32'h000000A2;   // beq  5==6  不跳
      expected[2]  = 32'h000000B1;   // bneq 5!=6 跳
      expected[3]  = 32'h000000B2;   // bneq 5==5 不跳
      expected[4]  = 32'h000000C1;   // bgt  9>5  跳
      expected[5]  = 32'h000000C2;   // bgt  5>9  不跳
      expected[6]  = 32'h000000D1;   // blt  5<9  跳
      expected[7]  = 32'h000000D2;   // blt  9<5  不跳
      expected[8]  = 32'h000000E1;   // bge  9>=5 跳
      expected[9]  = 32'h000000E2;   // bge  5>=9 不跳
      expected[10] = 32'h000000F1;   // ble  5<=9 跳
      expected[11] = 32'h000000F2;   // ble  9<=5 不跳
   end

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "br.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         br_tb.clk, br_tb.rst,
         // 取指 / 微码控制：分支问题主要看这几个
         br_tb.soc.cu.pc_pointing,
         br_tb.soc.cu.past_pc,
         br_tb.soc.cu.mc_mpc,
         br_tb.soc.cu.mc_opcode,
         br_tb.soc.cu.mc_ctrl_signal,
         // 分支专用信号
         br_tb.soc.cu.pc_branch_en,
         br_tb.soc.cu.pc_branch_type,
         br_tb.soc.cu.pc_branch,
         br_tb.soc.cu.branch_happen,
         br_tb.soc.cu.dtmp0,
         // IR / 译码
         br_tb.soc.cu.ir_instruct_out,
         br_tb.soc.cu.id_opcode,
         br_tb.soc.cu.id_rs1,
         br_tb.soc.cu.id_rs2,
         // ALU / 寄存器堆写口
         br_tb.soc.cu.alu_operate,
         br_tb.soc.cu.alu_res_comb,
         br_tb.soc.cu.rf.we,
         br_tb.soc.cu.rf.wa,
         br_tb.soc.cu.rf.wd);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "br.hex";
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
      cyc   = 0;

      $display("=== br: 6 条条件分支单独测试 (每条 2 个方向, 共 12 项) ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (soc.cu.rf.u_ram.mem[15] !== MARK);

      if (timed_out)
        $display("  !! 未在 %0d 拍内出现 marker 0xAA（流程跑飞或死循环）—— 仍然全量采样", MAXC);
      else
        $display("    marker (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      // r3..r14 顺序对应 12 个检查点
      for (i = 0; i < N; i = i + 1)
        got[i] = soc.cu.rf.u_ram.mem[3 + i];

      for (i = 0; i < N; i = i + 1) begin
         rn = 3 + i;
         if (got[i] === expected[i]) begin
            npass = npass + 1;
            $display("  PASS  %-6s r%-2d got=0x%08X", names[i], rn, got[i]);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-6s r%-2d got=0x%08X exp=0x%08X",
                     names[i], rn, got[i], expected[i]);
            if (got[i] === SENT)
              $display("        └ 走了错误分支：条件判断错，或该跳没跳 / 不该跳却跳了");
            else if (got[i] === 32'h0)
              $display("        └ 整段被跳过：正确路径和错误路径都没执行到（目标 PC 算错）");
         end
      end

      $display("    (寄存器速查: r3..r14 = %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X)",
               soc.cu.rf.u_ram.mem[3],  soc.cu.rf.u_ram.mem[4],  soc.cu.rf.u_ram.mem[5],
               soc.cu.rf.u_ram.mem[6],  soc.cu.rf.u_ram.mem[7],  soc.cu.rf.u_ram.mem[8],
               soc.cu.rf.u_ram.mem[9],  soc.cu.rf.u_ram.mem[10], soc.cu.rf.u_ram.mem[11],
               soc.cu.rf.u_ram.mem[12], soc.cu.rf.u_ram.mem[13], soc.cu.rf.u_ram.mem[14]);

      $display("BR SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("BR RESULT: PASS");
      else if (timed_out)
        $display("BR RESULT: FAIL (%0d/%0d 项不符, 且未跑到 marker)", nfail, N);
      else
        $display("BR RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
