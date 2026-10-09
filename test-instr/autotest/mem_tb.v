//=============================================================================
// mem_tb.v -- lui / lw / lb / sw / sb 单独测试台（配合 mem.asm）
//
// 用法：用同目录 run_mem.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 工作方式：
//   1. 上电前把 mem.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，等 r15 == 0xAA（mem.asm 末尾写的 marker）。
//   3. 采样：
//        lui/lw/lb  -> 读寄存器堆 soc.cu.rf.u_ram.mem[]
//        sw/sb      -> 读内存 soc.mem.ram.mem[]（不经过 lw，避免互相掩盖）
//   4. 与期望值比对。
//
// 波形：+vcd= 指定路径（run_mem.sh 传 build/mem.vcd），只导关键信号。
//
// 输出：
//   每条:  "  PASS  <name>  <tag> got=0x... [exp=0x...]"
//   汇总:  "MEM SUMMARY: <pass>/5 PASS, <fail> FAIL"
//   结论:  "MEM RESULT: PASS" 或 "MEM RESULT: FAIL (...)"
//   run_mem.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module mem_tb;

   localparam integer N     = 5;
   localparam [31:0]  MARK  = 32'h000000AA;
   localparam integer MAXC  = 50000;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         k, cyc;
   integer         npass, nfail;

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   // 读 32 位小端字（用于验证 sw 到底写了几字节）
   function [31:0] memw;
      input [15:0] a;
      begin
         memw = {ramb(a+3), ramb(a+2), ramb(a+1), ramb(a)};
      end
   endfunction

   task chk;
      input [8*24-1:0] nm;
      input [31:0]     got;
      input [31:0]     exp;
      input [8*40-1:0] tag;
      begin
         if (got === exp) begin
            npass = npass + 1;
            $display("  PASS  %-6s %-11s got=0x%08X", nm, tag, got);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-6s %-11s got=0x%08X exp=0x%08X", nm, tag, got, exp);
         end
      end
   endtask

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "mem.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         mem_tb.clk, mem_tb.rst,
         mem_tb.soc.cu.pc_pointing,
         mem_tb.soc.cu.mc_mpc,
         mem_tb.soc.cu.mc_opcode,
         mem_tb.soc.cu.mc_ctrl_signal,
         mem_tb.soc.cu.ir_instruct_out,
         mem_tb.soc.cu.id_opcode,
         mem_tb.soc.cu.alu_operate,
         mem_tb.soc.cu.alu_done,
         mem_tb.soc.cu.rf.we,
         mem_tb.soc.cu.rf.wa,
         mem_tb.soc.cu.rf.wd,
         // 总线（访存主要看这些）
         mem_tb.soc.cu.req_valid,
         mem_tb.soc.cu.req_we,
         mem_tb.soc.cu.req_addr,
         mem_tb.soc.cu.req_wdata,
         mem_tb.soc.cu.req_byte_en,
         mem_tb.soc.cu.req_ready,
         mem_tb.soc.cu.req_done);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "mem.hex";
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

      $display("=== mem: lui / lw / lb / sw / sb 单独测试 (各一次) ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (未在 %0d 拍内出现 marker 0xAA：取指/顺序执行可能没走到末尾)", MAXC);
         $display("MEM SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("MEM RESULT: FAIL (timeout waiting marker)");
         $finish;
      end
      $display("    marker (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      // lui / lw / lb —— 看寄存器
      chk("lui", soc.cu.rf.u_ram.mem[3], 32'h0000F000, "r3");
      chk("lw",  soc.cu.rf.u_ram.mem[4], 32'h11223344, "r4");
      chk("lb",  soc.cu.rf.u_ram.mem[5], 32'h0000005A, "r5");

      // sw / sb —— 看内存（不经过 lw）
      chk("sw",  memw(16'h0300), 32'h00001234, "mem[0x300]");
      chk("sb",  memw(16'h0304), 32'h000000A5, "mem[0x304]");

      $display("    (内存速查: 0x300=%08X 0x304=%08X 0x200=%08X 0x204=%08X)",
               memw(16'h0300), memw(16'h0304), memw(16'h0200), memw(16'h0204));

      $display("MEM SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("MEM RESULT: PASS");
      else
        $display("MEM RESULT: FAIL (%0d/%0d 条不符)", nfail, N);
      $finish;
   end

endmodule
