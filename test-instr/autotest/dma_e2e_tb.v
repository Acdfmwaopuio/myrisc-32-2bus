//=============================================================================
// dma_e2e_tb.v -- 端到端：跑整个 SoC，让 **CPU 程序真的去用 DMA**
//
//   bash test-instr/autotest/run_dma_e2e.sh
//
// 与另外两个 DMA 测试的分工
// -------------------------
//   run_dma.sh     只例化 dma_ctrl + 自带小译码器  → 验"引擎搬得对不对"
//   run_owner.sh   只例化北桥 + bus_ctrl_reg       → 验"谁能让谁碰"
//   本套           跑**整个 SoC + 微码 + 汇编**     → 验"程序能不能把 DMA 用起来"
//
// 它怎么判
// --------
//   1. 程序自己把 8 个结果字写在 block0 的 0x1000，tb 逐个核对；
//   2. **另外**从 DMA 的主机口独立数一遍"写事务"（`soc.dma.m_req_*`）——
//      这是不信程序的物证：违规那次必须 0 笔写，正常那次必须恰好 NCPY 笔；
//   3. 再直接从 RAM 里逐字比对 data1 与 data4（不依赖程序自报）。
//
// 期望值全部与 dma_e2e.asm 头部的表一一对应。
//=============================================================================
`timescale 1ns/1ps
module dma_e2e_tb;

   //========================================================================
   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;   // 8 位准双向 GPIO

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .usart1_tx(), .usart1_clkout(),
                    .usart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   //========================================================================
   // 与 dma_e2e.asm 约定的常量
   //========================================================================
   localparam integer NCPY   = 64;
   localparam [31:0]  SRC0   = 32'hA5A50000;   // data1[0]
   localparam [31:0]  SRC63  = 32'hA5A5003F;   // data1[63] = SRC0 + 63
   localparam [31:0]  R_BASE = 32'h1000;       // 结果字基址（block0）
   localparam [31:0]  MARK   = 32'h0000_00AA;  // r15 结束标记（.asm 版）
   // C 版设不了 r15，所以它往 0x0FFC 写一个 done magic。两种任一都算跑完，
   // 于是 asm 版和 C 版共用这一套判据 —— 顺带证明两者语义一致。
   localparam [31:0]  DONE_MAGIC = 32'h0000_C0DE;
   localparam integer DONE_IDX   = (32'h0FFC >> 2);

   // 结果字下标（+0x00 起，每 4 字节一个）
   localparam integer R_ST_A  = 0,   // 违规后的 STAT
                      R_PERR = 1,   // PERR
                      R_DST_A= 2,   // 违规后的 data4[0]
                      R_ST_B = 3,   // 正常后的 STAT
                      R_SPIN = 4,   // 等待期间的轮询圈数
                      R_NBAD = 5,   // 比对失败字数
                      R_D0   = 6,   // data4[0]
                      R_D63  = 7;   // data4[63]

   function [31:0] rword;
      input integer i;
      rword = soc.mem.ram.mem[(R_BASE >> 2) + i];
   endfunction

   //========================================================================
   // 独立计数：DMA 主机口上的**写事务**（不信程序自报）
   //   违规那次应该 0 笔（第一笔是读 data1 就被拒了，一次都没写成）
   //   正常那次应该恰好 NCPY 笔
   //========================================================================
   integer nwr = 0;
   reg     wr_d = 1'b0;
   wire    dma_wr = soc.dma.m_req_valid && soc.dma.m_req_we;

   always @(posedge clk) begin
      wr_d <= dma_wr;
      if (dma_wr && !wr_d) nwr = nwr + 1;   // 上升沿算一笔
   end

   // 违规监视：只打**上升沿**（一笔违规会持续好几拍，全打会把日志淹掉）。
   // 这是很好的"物证"：它的每一项都能直接指出是谁、在什么地址上撞了谁。
   //
   // 顺带在**第一次 DMA 违规的那一刻**给写事务计数做个快照 —— 后面正常搬运
   // 会让 nwr 涨到 64，所以不能拿最终值去判"违规时一笔都没写成"。
   reg     perr_d = 1'b0;
   integer nwr_at_viol = -1;
   always @(posedge clk) begin
      perr_d <= soc.nb.perr_set;
      if (soc.nb.perr_set && !perr_d) begin
         $display("  [viol] dev=%0d is_dma=%b is_cpu=%b | h1_valid=%b h1_addr=%h h1_sel=%b own_lat=%b",
                  soc.nb.perr_dev, soc.nb.perr_is_dma, soc.nb.perr_is_cpu,
                  soc.h1_req_valid, soc.h1_req_addr, soc.nb.h1_sel, soc.nb.own_lat);
         if (soc.nb.perr_is_dma && nwr_at_viol < 0) nwr_at_viol = nwr;
      end
   end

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
            $display("  PASS  %-20s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-20s %0s", nm, note); end
      end
   endtask

   //========================================================================
   reg [8*256-1:0] hexpath;
   integer         k, cyc, tmo, badwords;

   reg [31:0] st_a, perr_v, dst_a, st_b, spins, nbad, d0, d63;

   // ---- 预装程序 ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "dma_e2e_words.hex";
      #1;
      // block0 只有 16K = 4096 字；程序与结果字都在这里（data1-4 由程序自己写）
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   // ---- 主流程：等 marker，然后核对 ----
   initial begin
      $display("=== dma_e2e: CPU 程序使用 DMA 的端到端测试 ===");

      cyc = 0;
      while ((soc.cu.rf.regs[15] !== MARK)
          && (soc.mem.ram.mem[DONE_IDX] !== DONE_MAGIC)
          && (cyc < 200000)) begin
         @(negedge clk);
         cyc = cyc + 1;
      end
      tmo = (soc.cu.rf.regs[15] !== MARK)
         && (soc.mem.ram.mem[DONE_IDX] !== DONE_MAGIC);

      chk("marker", !tmo, "程序跑到末尾（r15=0xAA 或 done magic）");
      if (tmo) begin
         $display("  !! 超时：程序没跑完。很可能是 DMA 把 CPU 卡住了");
         $display("\nDMA_E2E SUMMARY: %0d PASS, %0d FAIL\nDMA_E2E RESULT: FAIL (timeout)",
                  npass, nfail + 1);
         $finish;
      end
      $display("  （跑完用了 %0d 拍）", cyc);

      // ---- 取回 8 个结果字 ----
      st_a  = rword(R_ST_A);
      perr_v= rword(R_PERR);
      dst_a = rword(R_DST_A);
      st_b  = rword(R_ST_B);
      spins = rword(R_SPIN);
      nbad  = rword(R_NBAD);
      d0    = rword(R_D0);
      d63   = rword(R_D63);

      // 结果字速查（失败时最有用的那一行）
      $display("  结果字: STAT_a=%h  PERR=%h  dst_a=%h  STAT_b=%h",
               st_a, perr_v, dst_a, st_b);
      $display("          spins=%0d  nbad=%h  d0=%h  d63=%h   |  DMA 写事务 %0d 笔",
               spins, nbad, d0, d63, nwr);

      //====================================================================
      $display("-- A. 故意违规（不给所有权就启动）--");
      //====================================================================
      chk("A.err",   st_a[2] === 1'b1, "STAT.err=1（DMA 被总线拒绝）");
      chk("A.done0", st_a[1] === 1'b0, "STAT.done=0（违规不算完成）");
      chk("A.busy0", st_a[0] === 1'b0, "STAT.busy=0（确实中止了）");

      chk("A.perr.valid", perr_v[15]  === 1'b1, "PERR.valid=1");
      chk("A.perr.dev",   perr_v[3:0] === 4'd1, "PERR 设备号 = 1 (data1)");
      chk("A.perr.dma",   perr_v[4]   === 1'b1, "PERR 标记违规方是 DMA");
      chk("A.perr.cpu",   perr_v[5]   === 1'b0, "PERR 没标 CPU");
      chk("A.perr.mem",   perr_v[6]   === 1'b1, "PERR 标记是内存设备");

      // 物证：**第一次违规那一刻**一笔写都还没发出去（违规发生在读 data1 上）；
      // 程序自己读的 data4[0] 也该还是 0
      chk("A.nowrite", nwr_at_viol === 0,
          "DMA 在违规那一刻 0 笔写事务（读就被拒了）");
      chk("A.dst0",    dst_a === 32'h0, "程序读到的 data4[0] 仍是 0");

      //====================================================================
      $display("-- B. 正常搬运（OWN 交给 DMA）--");
      //====================================================================
      chk("B.done",  st_b[1] === 1'b1, "STAT.done=1");
      chk("B.busy0", st_b[0] === 1'b0, "STAT.busy=0");
      chk("B.noerr", st_b[2] === 1'b0, "STAT.err=0（这次没违规）");

      chk("B.wrcnt", nwr === NCPY, "DMA 主机口恰好 64 笔写事务");
      chk("B.nbad",  nbad === 32'h0, "程序自己的比对：0 个字不一致");
      chk("B.d0",    d0  === SRC0,  "data4[0]  = 0xA5A50000");
      chk("B.d63",   d63 === SRC63, "data4[63] = 0xA5A5003F");

      //====================================================================
      $display("-- C. 判据 B：等待期间 CPU 没有停摆 --");
      //====================================================================
      // 64 笔 × 6 拍 ≈ 384 拍，而轮询一圈约 33 拍 → 期望十几次。
      // 真被卡住的话这里会是 1（进了循环就再也回不来）。
      chk("C.spins", spins > 32'd3,
          "等待期间主循环转了好几圈（不是被 DMA 卡死）");

      //====================================================================
      $display("-- D. 独立核对：直接从 RAM 逐字比 data1 vs data4 --");
      //====================================================================
      badwords = 0;
      for (k = 0; k < NCPY; k = k + 1) begin
         if (soc.d1.ram.mem[k] !== (SRC0 + k))     badwords = badwords + 1;
         if (soc.d4.ram.mem[k] !== soc.d1.ram.mem[k]) badwords = badwords + 1;
      end
      chk("D.ram", badwords === 0,
          "64 个字逐字一致，且源就是 CPU 填的那个序列");

      //====================================================================
      if (nfail == 0)
        $display("\nDMA_E2E SUMMARY: %0d PASS, 0 FAIL\nDMA_E2E RESULT: PASS", npass);
      else
        $display("\nDMA_E2E SUMMARY: %0d PASS, %0d FAIL\nDMA_E2E RESULT: FAIL",
                 npass, nfail);
      $finish;
   end

   // 兜底超时（比上面那个更宽）
   initial begin
      #20000000;
      $display("!! dma_e2e_tb 兜底超时");
      $display("\nDMA_E2E RESULT: FAIL (hard timeout)");
      $finish;
   end

endmodule
