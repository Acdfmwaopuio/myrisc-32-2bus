//=============================================================================
// jmp_tb.v -- jal / jalr 单独测试台（配合 jmp.asm）
//
// 用法：用同目录 run_jmp.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 工作方式：
//   1. 上电前把 jmp.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，等 r15 == 0xAA（jmp.asm 末尾写的 marker）。
//   3. **无论是否等到 marker 都全量采样并打印** —— 这两条指令一旦链接地址或
//      跳转目标算错，流程会乱跑，此时超时反而正是证据，不能直接放弃。
//   4. 采样全部来自寄存器堆 soc.cu.rf.u_ram.mem[]（不需要存储器）。
//
// 波形：+vcd= 指定路径（run_jmp.sh 传 build/jmp.vcd），只导关键信号。
//
// 输出：
//   每条:  "  PASS  <name>  <tag> got=0x... [exp=0x...]"
//   汇总:  "JMP SUMMARY: <pass>/9 PASS, <fail> FAIL"
//   结论:  "JMP RESULT: PASS" 或 "JMP RESULT: FAIL (...)"
//   run_jmp.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module jmp_tb;

   localparam integer N     = 9;
   localparam [31:0]  MARK  = 32'h000000AA;
   localparam integer MAXC  = 20000;

   // ---- 地址常量：必须与 jmp.asm 的 .org 布局一致 ----
   localparam [31:0] JAL_LINK_ADDR   = 32'h00000008;  // jal  下一条指令的地址
   localparam [31:0] JALR_LINK_ADDR  = 32'h00000010;  // jalr 下一条指令的地址

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         k, cyc;
   integer         npass, nfail;
   integer         timed_out;

   task chk;
      input [8*24-1:0] nm;
      input [31:0]     got;
      input [31:0]     exp;
      input [8*40-1:0] tag;
      begin
         if (got === exp) begin
            npass = npass + 1;
            $display("  PASS  %-12s %-6s got=0x%08X", nm, tag, got);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-12s %-6s got=0x%08X exp=0x%08X", nm, tag, got, exp);
         end
      end
   endtask

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "jmp.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         jmp_tb.clk, jmp_tb.rst,
         jmp_tb.soc.cu.pc_pointing,
         jmp_tb.soc.cu.past_pc,        // 本次改造的关键：指令地址锁存
         jmp_tb.soc.cu.mc_mpc,
         jmp_tb.soc.cu.mc_opcode,
         jmp_tb.soc.cu.mc_ctrl_signal,
         jmp_tb.soc.cu.ir_instruct_out,
         jmp_tb.soc.cu.id_opcode,
         jmp_tb.soc.cu.id_rdr,
         jmp_tb.soc.cu.id_rs1,
         jmp_tb.soc.cu.alu_operate,
         jmp_tb.soc.cu.alu_done,
         jmp_tb.soc.cu.rf.we,
         jmp_tb.soc.cu.rf.wa,
         jmp_tb.soc.cu.rf.wd,
         // 控制流相关
         jmp_tb.soc.cu.pc_branch_en,
         jmp_tb.soc.cu.pc_branch_type,
         jmp_tb.soc.cu.branch_happen,
         jmp_tb.soc.cu.is_ifetch,
         // 数据暂存（链接地址先落在这里）
         jmp_tb.soc.cu.dtmp0,
         jmp_tb.soc.cu.dtmp1);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "jmp.hex";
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

      $display("=== jmp: jal / jalr 单独测试 (各一次) ===");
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

      // 链接地址：jal / jalr 各自写入的"下一条指令地址"
      chk("jal.link",     soc.cu.rf.u_ram.mem[5],  JAL_LINK_ADDR,  "r5");
      chk("jalr.link",    soc.cu.rf.u_ram.mem[9],  JALR_LINK_ADDR, "r9");

      // 跳转目标：能跳过去才有这两个值
      chk("jal.target",   soc.cu.rf.u_ram.mem[11], 32'h000000B1,   "r11");
      chk("jalr.target",  soc.cu.rf.u_ram.mem[14], 32'h000000B2,   "r14");

      // 返回点：能从目标回到链接地址才有这两个值
      chk("jal.return",   soc.cu.rf.u_ram.mem[6],  32'h000000A1,   "r6");
      chk("jalr.return",  soc.cu.rf.u_ram.mem[10], 32'h000000A2,   "r10");

      // 陷阱格：正常流程绝不能落到这里
      chk("trap",         soc.cu.rf.u_ram.mem[12], 32'h00000000,   "r12");
      chk("trap",         soc.cu.rf.u_ram.mem[8],  32'h00000000,   "r8");

      // 收尾标志
      chk("marker",       soc.cu.rf.u_ram.mem[15], MARK,           "r15");

      // ---- 定向诊断：链接地址差 4 是最典型的症状 ----
      if (soc.cu.rf.u_ram.mem[5] === (JAL_LINK_ADDR + 4))
        $display("    [诊断] r5 == 期望+4：jal 的返回地址用的是已经 +4 过的 pc，不是 past_pc");
      if (soc.cu.rf.u_ram.mem[9] === (JALR_LINK_ADDR + 4))
        $display("    [诊断] r9 == 期望+4：jalr 的返回地址用的是已经 +4 过的 pc，不是 past_pc");

      $display("    (寄存器速查: r5=%08X r6=%08X r9=%08X r10=%08X r11=%08X r14=%08X r15=%08X)",
               soc.cu.rf.u_ram.mem[5], soc.cu.rf.u_ram.mem[6], soc.cu.rf.u_ram.mem[9],
               soc.cu.rf.u_ram.mem[10], soc.cu.rf.u_ram.mem[11], soc.cu.rf.u_ram.mem[14],
               soc.cu.rf.u_ram.mem[15]);

      $display("JMP SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("JMP RESULT: PASS");
      else if (timed_out)
        $display("JMP RESULT: FAIL (%0d/%0d 项不符, 且未跑到 marker)", nfail, N);
      else
        $display("JMP RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
