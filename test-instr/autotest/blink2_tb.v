`timescale 1ns/1ps

module blink2_tb;

   localparam integer MAXC  = 2000000;	// 超时上限
   localparam integer NEED0 = 5;	// 至少抓到 5 次 LED0 翻转
   localparam integer NEED1 = 8;	// LED1 快，多抓几次
   localparam integer RATIO_NUM = 2;	// 期望 LED1/LED0 ≈ 2
   localparam integer RATIO_DEN = 1;
   localparam integer TOL_PCT   = 15;	// 周期抖动容差：实测周期的 15%

   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .uart1_tx(),
                    .uart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   // 总线违规计数：写错地址是"静默成功"，必须显式盯
   integer nviol = 0;
   reg     perr_d = 1'b0;
   always @(posedge clk) begin
      perr_d <= soc.nb.perr_set;
      if (soc.nb.perr_set && !perr_d) nviol = nviol + 1;
   end

   // 记分
   integer npass = 0, nfail = 0;
   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-22s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-22s %0s", nm, note); end
      end
   endtask

   // 预装程序
   reg [8*256-1:0] hexpath;
   integer         k;
   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "blink2.words.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   // 采样：按位记录每次翻转的时刻
   localparam integer MAXE = 64;
   integer   t0 [0:MAXE-1], t1 [0:MAXE-1];
   integer   n0, n1, cyc, badhi, bothchg;
   reg [7:0] cur, last;
   reg       p0, p1;

   integer i, d, dmin, dmax, dsum, dcnt, m0, m1;

   initial begin
      $display("=== blink2: 两个线程 / 两颗 LED / 不同间隔 ===");

      @(negedge rst);
      @(negedge clk);

      last    = soc.gpio_dev.odr0;
      cyc     = 0;
      n0      = 0;
      n1      = 0;
      badhi   = 0;
      bothchg = 0;

      // 抓够两次翻转就停（LED1 要求多一倍，好算周期）
      while (cyc < MAXC && (n0 < NEED0 || n1 < NEED1)) begin
         @(negedge clk);
         cyc = cyc + 1;
         cur = soc.gpio_dev.odr0;
         if (cur !== last) begin
            if (cur[7:4] !== 4'h0) badhi = badhi + 1;
            p0 = cur[0] !== last[0];
            p1 = cur[1] !== last[1];
            // ⚠ 第一次变化是 main 里 `GPIO0_ODR = GPIO0_LED_ALL_OFF` 那一下，
            //   两位同时翻是**应该的**，不是丢更新 —— 从第一次 LED0 翻转之后才算。
            if (p0 && p1 && (n0 > 0)) bothchg = bothchg + 1;
            if (p0 && n0 < MAXE) begin t0[n0] = cyc; n0 = n0 + 1; end
            if (p1 && n1 < MAXE) begin t1[n1] = cyc; n1 = n1 + 1; end
            last = cur;
         end
      end

      $display("  LED0 翻转时刻(拍):");
      $write("   ");
      for (i = 0; i < (n0 < 8 ? n0 : 8); i = i + 1) $write(" %0d", t0[i]);
      $write("\n  LED1 翻转时刻(拍):\n   ");
      for (i = 0; i < (n1 < 16 ? n1 : 16); i = i + 1) $write(" %0d", t1[i]);
      $write("\n");

      // 1) 两颗都在翻
      chk("LED0 在翻转", n0 >= NEED0,
          $sformatf("抓到 %0d 次（要 >= %0d）", n0, NEED0));
      chk("LED1 在翻转", n1 >= NEED1,
          $sformatf("抓到 %0d 次（要 >= %0d）", n1, NEED1));

      // 2) 周期恒定（最强判据：寄存器现场没丢）
      // ⚠ t[0] 是 main 里 `GPIO0_ODR = GPIO0_LED_ALL_OFF` 那一下，**不是一次翻转**；
      //   所以周期统计一律从 i=2 起（第一个真实周期要跨两次翻转）。
      dmin = 100000000; dmax = 0; dsum = 0; dcnt = 0;
      for (i = 2; i < n0; i = i + 1) begin
         d = t0[i] - t0[i-1];
         if (d < dmin) dmin = d;
         if (d > dmax) dmax = d;
         dsum = dsum + d;
         dcnt = dcnt + 1;
      end
      m0 = (dcnt > 0) ? (dsum / dcnt) : 0;
      chk("LED0 周期恒定", (dcnt >= 3) && ((dmax - dmin) * 100 <= dmax * TOL_PCT)
                           && (dmax < 100000000),
          $sformatf("均值=%0d min=%0d max=%0d 差=%0d (容差 %0d%%)", m0, dmin, dmax,
                    dmax - dmin, TOL_PCT));

      dmin = 100000000; dmax = 0; dsum = 0; dcnt = 0;
      for (i = 2; i < n1; i = i + 1) begin
         d = t1[i] - t1[i-1];
         if (d < dmin) dmin = d;
         if (d > dmax) dmax = d;
         dsum = dsum + d;
         dcnt = dcnt + 1;
      end
      m1 = (dcnt > 0) ? (dsum / dcnt) : 0;
      chk("LED1 周期恒定", (dcnt >= 3) && ((dmax - dmin) * 100 <= dmax * TOL_PCT)
                           && (dmax < 100000000),
          $sformatf("均值=%0d min=%0d max=%0d 差=%0d (容差 %0d%%)", m1, dmin, dmax,
                    dmax - dmin, TOL_PCT));

      chk("周期比 ≈ LED1:LED0", (m0 > 0) && (m1 > 0) &&
          (m1 * RATIO_DEN * 100 > m0 * RATIO_NUM * (100 - TOL_PCT)) &&
          (m1 * RATIO_DEN * 100 < m0 * RATIO_NUM * (100 + TOL_PCT)),
          $sformatf("LED0 均值=%0d LED1 均值=%0d 比=%0d.%02d 期望 %0d:%0d",
                    m0, m1, ((m1*100)/m0)/100, ((m1*100)/m0) % 100,
                    RATIO_NUM, RATIO_DEN));

      // 4) ODR 高 4 位没被搅
      chk("ODR[7:4] 全程恒 0", badhi === 0,
          $sformatf("badhi=%0d 末值 odr=%h", badhi, soc.gpio_dev.odr0));

      // 5) 没有"两位同拍翻转"（那是读改写被抢占丢了更新）
      chk("无同拍双翻（RMW 原子）", bothchg === 0,
          $sformatf("bothchg=%0d", bothchg));

      // 6) 无总线违规
      chk("全程无总线违规", nviol === 0,
          $sformatf("nviol=%0d", nviol));

      $display("");
      $display("BLINK2 SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail === 0)
        $display("BLINK2 RESULT: PASS");
      else
        $display("BLINK2 RESULT: FAIL (%0d)", nfail);
      $finish;
   end

endmodule
