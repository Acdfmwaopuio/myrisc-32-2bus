//=============================================================================
// dma_vs_cpu_tb.v -- 【性能对照】CPU 搬数据到 GPIO 的拍数基线
//
//   跑 dma_vs_cpu.asm（5 条指令的拷贝循环），量出**拍/样本**，
//   和 DMA 版实测值（6.00 拍/样本，来自 dma_tb.v 的 114 次波形输出）对比。
//
// 为什么要有这个测试
// ------------------
//   doc/dma-design.md §9.5：DMA 的价值不能只写"更快"，得有个可复现的数。
//   这支 tb 就是那个数在**仿真侧**的锚点：
//     * 功能上：100 个样本必须一个不少、一个不错地写到 GPIO；
//     * 性能上：拍/样本要落在护栏区间里 —— 一旦有人把取指/RAM 通路弄慢了
//       （比如又把宽 RAM 换回字节串行），这里会立刻红。
//
//   ⚠ 拍数是**仿真值**，是零延迟模型。真板上会受 BSRAM 读延迟、桥的 mux
//     层数、GPIO 扇出影响，所以 doc 的 P5 要求上机再量一次。这份 tb 和
//     那支 .asm 就是上机要复用的同一份程序。
//
//   ⚠ 现在 DMA 还没接进 soc（P0/P1 未做），所以这里只量 CPU 侧，DMA 侧
//     引用的是 dma_tb 实测的常数。等 P1/P2 做完，把 DMA 也接上以后，
//     这个 tb 可以顺手扩成"真的在同一次仿真里两边都跑一遍"。
//
// ── 用法 ──────────────────────────────────────────────────────────────────
//   bash test-instr/autotest/run_dma_vs_cpu.sh
//
// 输出：
//   汇总: "DMA_VS_CPU SUMMARY: <pass> PASS, <fail> FAIL"
//   结论: "DMA_VS_CPU RESULT: PASS" / "DMA_VS_CPU RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module dma_vs_cpu_tb;

   // ---- 与 dma_vs_cpu.asm 里的 `li r7, 100` 必须一致 ----
   localparam integer NCPY = 100;
   localparam [31:0]  SRC_BASE = 32'h0000_1000;
   localparam [31:0]  GPIO_ADDR = 32'hFFFF_F800;   // 新内存图：MMIO 顶端，偏移 -0x800

   // ---- 性能护栏（拍/样本）----
   //   仿真基线 54.00。区间给得比较宽：这是"防止通路变慢"的护栏，不是精确断言。
   //   数字动了先看是不是有意改的 —— 是有意改的就更新这里的基线和 doc §9.5。
   localparam real CPS_LO   = 40.0;
   localparam real CPS_HI   = 62.0;

   // ---- DMA 侧参照值（dma_tb.v 实测：684 拍 / 114 次）----
   localparam real DMA_CPS  = 6.00;

   reg clk = 0, rst = 1;
   always #5 clk = ~clk;

   wire [7:0] gpio;   // 8 位准双向 GPIO

   myrisc32_soc soc (
      .clk(clk), .rst(rst),
      .usart1_tx(), .usart1_clkout(),
      .usart1_rx(1'b1),
      .exti(5'b0), .gpio(gpio));

   //========================================================================
   // 观测：GPIO 写事务 + 它写出去的数据
   //   北桥改成 2 主 10 从之后，"公共通路 s_we/s_wdata"没有了，每个设备有自己
   //   一套端口。GPIO 是设备号 7，所以看 d7_* 即可。
   //   d7_valid = req_valid && gpio 被选中，而 gpio_reg 的 ready/done 恒 1，
   //   所以 CPU 的写事务只持续一拍，(d7_valid && d7_we) 恰好一拍。
   //========================================================================
   wire        gpio_wr = soc.nb.d7_valid && soc.nb.d7_we;
   wire [31:0] gpio_wdat = soc.nb.d7_wdata;

   integer cyc = 0;
   always @(posedge clk) cyc = cyc + 1;

   integer    nwr  = 0;
   integer    c0   = -1;        // 第一笔写的拍号
   integer    c1   = -1;        // 最后一笔写的拍号
   integer    nbad = 0;
   integer    i, k;
   reg [31:0] seen [0:NCPY-1];

   always @(posedge clk) begin
      if (gpio_wr) begin
         if (c0 < 0) c0 = cyc;
         c1 = cyc;
         if (nwr < NCPY) seen[nwr] = gpio_wdat;
         nwr = nwr + 1;
      end
   end

   //========================================================================
   // 记分
   //========================================================================
   integer npass = 0, nfail = 0;
   real    cps, ratio;

   task chk(input string nm, input ok, input string note);
      begin
         if (ok) begin npass = npass + 1; $display("  PASS  %-16s %0s", nm, note); end
         else    begin nfail = nfail + 1; $display("  FAIL  %-16s %0s", nm, note); end
      end
   endtask

   //========================================================================
   // 主流程
   //========================================================================
   reg [8*256-1:0] hexpath;

   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "dma_vs_cpu.hex";

      // 清零 block0（16K = 4096 字），再装程序
      for (k = 0; k < 4096; k = k + 1) soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);

      // 源数据：NCPY 个可区分的字（0xC0DE_0000 + i）
      for (i = 0; i < NCPY; i = i + 1)
        soc.mem.ram.mem[(SRC_BASE >> 2) + i] = 32'hC0DE_0000 + i;

      #100 rst = 1'b0;
      wait (nwr >= NCPY);
      repeat (5) @(posedge clk);

      $display("=== dma_vs_cpu: CPU 搬 RAM -> GPIO 的拍数基线 ===");

      // ---- 功能 ----
      chk("cnt", nwr == NCPY, "GPIO 恰好被写 NCPY 次");
      nbad = 0;
      for (i = 0; i < NCPY && i < nwr; i = i + 1)
        if (seen[i] !== (32'hC0DE_0000 + i)) nbad = nbad + 1;
      chk("data", nbad == 0, "每个样本写出去的值都对");

      // ---- 性能 ----
      cps = (c1 - c0) * 1.0 / (nwr - 1);
      ratio = cps / DMA_CPS;

      $display("");
      $display("  首笔/末笔拍号      : %0d / %0d", c0, c1);
      $display("  首末之间的总拍数   : %0d", c1 - c0);
      $display("  CPU  拍/样本       : %0.2f", cps);
      $display("  DMA  拍/样本       : %0.2f   （dma_tb 实测：684/114）", DMA_CPS);
      $display("  倍数               : %0.2fx", ratio);
      $display("  护栏区间           : [%0.1f, %0.1f]", CPS_LO, CPS_HI);
      $display("");

      chk("perf.band", (cps >= CPS_LO) && (cps <= CPS_HI),
          "拍/样本落在护栏区间内（慢了会红）");
      chk("perf.ratio", ratio > 1.0,
          "DMA 至少比 CPU 快（倍数见上）");

      $display("");
      $display("DMA_VS_CPU SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail == 0) $display("DMA_VS_CPU RESULT: PASS");
      else            $display("DMA_VS_CPU RESULT: FAIL (%0d 项)", nfail);
      $finish;
   end

   // 兜底超时
   initial begin
      #2_000_000;
      $display("DMA_VS_CPU RESULT: FAIL (超时：程序没跑完)");
      $finish;
   end

endmodule
