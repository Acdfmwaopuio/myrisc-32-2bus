//=============================================================================
// c_ops_tb.v -- 新 ISA 指令（lbu/lb/lhu/lh/sh/srai/sra/sextb/sexth）的整机语义测试
//
//   bash test-instr/autotest/run_c_ops.sh
//
// 它验的是"**算得对**"，不是"编得过"：
//   程序（c_ops_probe.c，经 cproc → qbe → 汇编器）把 27 个结果字写在 block0
//   的 0x1000，末尾往 0x0FFC 写 0xC0DE；本 tb 等 done magic，然后逐字核对。
//
//   判据表与 c_ops_probe.c 头部一一对应。
//
// 为什么要跑整个 SoC 而不是只看汇编：
//   16 位读写/符号扩展/算术右移的错法都是"静默算错"（符号扩展、符号位填充），
//   汇编看起来完全正常。只有真跑一遍才能抓住。
//
// 完成标志：C 设不了 r15，所以用 0x0FFC 的 done magic（沿用 dma_e2e 的约定）。
//=============================================================================
`timescale 1ns/1ps
module c_ops_tb;

   //========================================================================
   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .uart1_tx(),
                    .uart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   //========================================================================
   // 与 c_ops_probe.c 约定的常量
   //========================================================================
   localparam [31:0] R_BASE     = 32'h1000;
   localparam [31:0] DONE_MAGIC = 32'h0000_C0DE;
   localparam integer DONE_IDX  = (32'h0FFC >> 2);

   localparam integer R_LOADUH     = 0,
                      R_STOREH     = 1,
                      R_SAR3       = 2,
                      R_SAR1       = 3,
                      R_SAR31      = 4,
                      R_SAR0       = 5,
                      R_POSSHIFT   = 6,
                      R_ROUND      = 7,
                      R_LOADSH_NEG = 8,
                      R_LOADSH_MIN = 9,
                      R_LOADSH_MAX = 10,
                      R_STOREH_NEG = 11,
                      R_LOADSH_LOC = 12,
                      R_LOADSH_PTR = 13,
                      R_EXTSH      = 14,
                      R_S16_SAR    = 15,
                      R_STOREH_KEEP = 16,
                      R_LOADS_B8   = 17,
                      R_LOADS_B80  = 18,
                      R_LOADS_BPTR = 19,
                      R_STOREB_NEG = 20,
                      R_EXTSB      = 21,
                      R_CHAR_U     = 22,
                      R_VAR_SAR    = 23,
                      R_ANDI       = 24,
                      R_ORI        = 25,
                      R_XORI       = 26;

   function [31:0] rword;
      input integer i;
      rword = soc.mem.ram.mem[(R_BASE >> 2) + i];
   endfunction

   //========================================================================
   // 记分
   //========================================================================
   integer npass = 0, nfail = 0;
   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-12s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-12s %0s", nm, note); end
      end
   endtask

   //========================================================================
   reg [8*256-1:0] hexpath;
   integer         k, cyc, tmo;

   // ---- 预装程序 ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "c_ops_words.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   // ---- 主流程 ----
   initial begin
      $display("=== c_ops: 后端新操作（loaduh / loadsh / storeh / extsh / sar）语义测试 ===");

      cyc = 0;
      while ((soc.mem.ram.mem[DONE_IDX] !== DONE_MAGIC) && (cyc < 200000)) begin
         @(negedge clk);
         cyc = cyc + 1;
      end
      tmo = (soc.mem.ram.mem[DONE_IDX] !== DONE_MAGIC);

      chk("marker", !tmo, "程序跑到末尾（0x0FFC = 0xC0DE）");
      if (tmo) begin
         $display("  !! 超时：程序没跑完（可能编出来的指令跑飞了）");
         $display("\nC_OPS SUMMARY: %0d PASS, %0d FAIL\nC_OPS RESULT: FAIL (timeout)",
                  npass, nfail + 1);
         $finish;
      end
      $display("  （跑完用了 %0d 拍）", cyc);
      $display("  结果字: %h %h %h %h %h %h %h %h",
               rword(0), rword(1), rword(2), rword(3),
               rword(4), rword(5), rword(6), rword(7));
      $display("          %h %h %h %h %h %h %h %h",
               rword(8), rword(9), rword(10), rword(11),
               rword(12), rword(13), rword(14), rword(15));
      $display("          %h", rword(16));
      $display("          %h %h %h %h %h %h %h",
               rword(17), rword(18), rword(19),
               rword(20), rword(21), rword(22), rword(23));
      $display("          %h %h %h",
               rword(24), rword(25), rword(26));

      //====================================================================
      $display("-- A. loaduh（无符号 16 位读）--");
      //====================================================================
      chk("A.loaduh", rword(R_LOADUH) === 32'h0000_1234,
          "读到 0x00001234（高字节不能带符号扩展）");

      //====================================================================
      $display("-- B. storeh + loaduh（16 位写 / 读往返）--");
      //====================================================================
      chk("B.storeh", rword(R_STOREH) === 32'h0000_ABCD,
          "写 0xABCD 读回 0x0000ABCD");

      //====================================================================
      $display("-- C. sar（有符号右移，常数）--");
      //====================================================================
      chk("C.n3",  rword(R_SAR3)  === 32'hFFFF_FFFC, "-32 >> 3  = 0xFFFFFFFC");
      chk("C.n1",  rword(R_SAR1)  === 32'hFFFF_FFF0, "-32 >> 1  = 0xFFFFFFF0");
      chk("C.n31", rword(R_SAR31) === 32'hFFFF_FFFF, "-32 >> 31 = 0xFFFFFFFF");
      chk("C.n0",  rword(R_SAR0)  === 32'hFFFF_FFE0, "-32 >> 0  = 0xFFFFFFE0（n=0 边界）");
      chk("C.pos", rword(R_POSSHIFT) === 32'h0000_000C, "100 >> 3  = 12（正数不补 1）");

      //====================================================================
      $display("-- D. 组合：sar 的结果再经 16 位存储往返 --");
      //====================================================================
      chk("D.round", rword(R_ROUND) === 32'h0000_FFFE,
          "(-32>>4) = 0xFFFFFFFE，截 16 位后读回 0x0000FFFE");

      //====================================================================
      $display("-- E. loadsh（有符号 16 位读，全局地址）--");
      //====================================================================
      chk("E.neg", rword(R_LOADSH_NEG) === 32'hFFFF_FFFE,
          "short -2     -> 0xFFFFFFFE（bit15 要扩到高 16 位）");
      chk("E.min", rword(R_LOADSH_MIN) === 32'hFFFF_8000,
          "short -32768 -> 0xFFFF8000（0x8000 最容易错成 0x00008000）");
      chk("E.max", rword(R_LOADSH_MAX) === 32'h0000_7FFF,
          "short 32767  -> 0x00007FFF（正数不能补 1）");

      //====================================================================
      $display("-- F. storeh 负数 + loadsh（16 位往返）--");
      //====================================================================
      chk("F.neg", rword(R_STOREH_NEG) === 32'hFFFF_FFE0,
          "写 -32 读回 0xFFFFFFE0");

      //====================================================================
      $display("-- G. loadsh 的另外两种地址形式 --");
      //====================================================================
      chk("G.slot", rword(R_LOADSH_LOC) === 32'hFFFF_FFFD,
          "栈槽局部 short -3 -> 0xFFFFFFFD（RSlot 地址）");
      chk("G.ptr",  rword(R_LOADSH_PTR) === 32'hFFFF_FFE0,
          "通过指针读 short -32 -> 0xFFFFFFE0（RTmp 地址）");

      //====================================================================
      $display("-- H. extsh（int -> short -> int，符号扩展）--");
      //====================================================================
      chk("H.extsh", rword(R_EXTSH) === 32'hFFFF_8000,
          "extsh(0x00008000) = 0xFFFF8000");

      //====================================================================
      $display("-- I. 负 short 参与算术 --");
      //====================================================================
      chk("I.sar", rword(R_S16_SAR) === 32'hFFFF_FFF0,
          "-32 >> 1 = -16 = 0xFFFFFFF0（先 loadsh 再 sar）");

      //====================================================================
      $display("-- J. storeh 全局后 data 仍被使用 --");
      //====================================================================
      chk("J.keep", rword(R_STOREH_KEEP) === 32'hFFFF_FFF9,
          "keep_s16(-7) 返回 -7（storeh 合成不能就地改掉 data）");

      //====================================================================
      $display("-- K. loadsb（有符号 char 读：lb 零扩展 + 后端补符号）--");
      //====================================================================
      chk("K.ff",  rword(R_LOADS_B8) === 32'hFFFF_FFFF,
          "signed char -1 -> 0xFFFFFFFF");
      chk("K.80",  rword(R_LOADS_B80) === 32'hFFFF_FF80,
          "signed char -128 -> 0xFFFFFF80（lb 零扩展后会错成 0x00000080）");
      chk("K.ptr", rword(R_LOADS_BPTR) === 32'hFFFF_FF80,
          "通过指针读 signed char -128（RTmp 地址）");

      //====================================================================
      $display("-- L. storeb 负数 + loadsb / extsb --");
      //====================================================================
      chk("L.round", rword(R_STOREB_NEG) === 32'hFFFF_FFFE,
          "写 -2 读回 0xFFFFFFFE");
      chk("L.extsb", rword(R_EXTSB) === 32'hFFFF_FF80,
          "extsb(0x80) = 0xFFFFFF80");

      //====================================================================
      $display("-- M. plain char（cproc 里无符号，必须零扩展）--");
      //====================================================================
      chk("M.char", rword(R_CHAR_U) === 32'h0000_00A5,
          "char 0xA5 -> 0x000000A5（不能补成 0xFFFFFFA5）");

      //====================================================================
      $display("-- N. 变量移位量的 sar（R 型 sra）--");
      //====================================================================
      chk("N.sra", rword(R_VAR_SAR) === 32'hFFFF_FFFC,
          "-32 >> 变量 3 = -4（sra rd, rs1, rs2）");

      //====================================================================
      $display("-- O. 逻辑立即数 andi / ori / xori --");
      //====================================================================
      chk("O.andi", rword(R_ANDI) === 32'h0000_0078,
          "0x12345678 & 0xFF = 0x78（andi，不能靠 li gp + and）");
      chk("O.ori",  rword(R_ORI)  === 32'h1234_567F,
          "0x12345678 | 0x0F = 0x1234567F（ori）");
      chk("O.xori", rword(R_XORI) === 32'h1234_5677,
          "0x12345678 ^ 0x0F = 0x12345677（xori）");

      //====================================================================
      if (nfail == 0)
        $display("\nC_OPS SUMMARY: %0d PASS, 0 FAIL\nC_OPS RESULT: PASS", npass);
      else
        $display("\nC_OPS SUMMARY: %0d PASS, %0d FAIL\nC_OPS RESULT: FAIL",
                 npass, nfail);
      $finish;
   end

   // 兜底超时
   initial begin
      #20000000;
      $display("!! c_ops_tb 兜底超时");
      $display("\nC_OPS RESULT: FAIL (hard timeout)");
      $finish;
   end

endmodule
