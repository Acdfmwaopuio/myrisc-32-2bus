`timescale 1ns/1ps

module led_flow_tb;

   localparam integer NSEQ = 9;		// 抓 9 次变化 => 8 段驻留
   localparam integer MAXC = 4000000;	// 超时上限（4M 拍）；正常几百 k 就够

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

   // 预装程序（block0 只有 4096 字）
   reg [8*256-1:0] hexpath;
   integer         k;

   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "led_flow_words.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   // 主流程：在 negedge clk 上采样 ODR，记下每次变化与间隔
   integer   cyc, n, tlast, i, badpat, badhi, dw, maxd, mind;
   reg [7:0] cur, last;
   reg [3:0] exp;
   reg [7:0] seq   [0:NSEQ-1];
   integer   dwell [0:NSEQ-1];

   initial begin
      $display("=== led_flow: C 流水灯端到端（ODR 序列 + 驻留拍数）===");

      @(negedge rst);
      @(negedge clk);
      last  = soc.gpio_dev.odr0;
      tlast = 0;
      cyc   = 0;
      n     = 0;

      while (n < NSEQ && cyc < MAXC) begin
         @(negedge clk);
         cyc = cyc + 1;
         cur = soc.gpio_dev.odr0;		// 记 8 位，不光低 4 位
         if (cur !== last) begin
            seq[n]   = cur;
            dwell[n] = cyc - tlast;	// 距上一次变化的拍数
            tlast    = cyc;
            last     = cur;
            n        = n + 1;
         end
      end

      chk("收到 NSEQ 次变化", n === NSEQ,
          $sformatf("n=%0d (上限 %0d 拍)", n, MAXC));

      // 把每次的驻留都打出来 —— 不等的时候一眼看出差在哪一段
      $write("  dwell =");
      for (i = 0; i < n; i = i + 1) $write(" %0d", dwell[i]);
      $write("\n");

      // 1. 低 4 位序列：0xE 0xD 0xB 0x7 循环（低电平点亮 => 哪一位是 0 哪颗亮）
      //    全 8 位一起核，顺带就证明了高 4 位没被搅（下面第 2 条单独报，便于定位）
      badpat = 0;
      if (n === NSEQ) begin
         for (i = 0; i < NSEQ; i = i + 1) begin
            case (i % 4)
              0: exp = 4'hE;
              1: exp = 4'hD;
              2: exp = 4'hB;
              default: exp = 4'h7;
            endcase
            if (seq[i][3:0] !== exp) begin
               badpat = badpat + 1;
               $display("     seq[%0d]=%h 低 4 位期望 %h", i, seq[i], exp);
            end
         end
      end
      chk("ODR[3:0] = E,D,B,7 循环", (n === NSEQ) && (badpat === 0),
          $sformatf("badpat=%0d", badpat));

      // 2. 高 4 位恒 0（gpio[7:4] 是 LCD_DEN + I2S 三根线，流水灯不该碰）
      badhi = 0;
      if (n === NSEQ) begin
         for (i = 0; i < NSEQ; i = i + 1)
           if (seq[i][7:4] !== 4'h0) badhi = badhi + 1;
      end
      chk("ODR[7:4] 全程恒 0", badhi === 0,
          $sformatf("badhi=%0d 末值 odr=%h", badhi, soc.gpio_dev.odr0));

      dw = 0;
      maxd = 0; mind = 999999999;
      if (n === NSEQ) begin
         for (i = 1; i < NSEQ; i = i + 1) begin
            if (dwell[i] > maxd) maxd = dwell[i];
            if (dwell[i] < mind) mind = dwell[i];
         end
         if (maxd - mind > 100) dw = maxd - mind;
      end
      chk("每颗灯驻留拍数一致", dw === 0,
          $sformatf("min=%0d max=%0d 差=%0d (容差 100)", mind, maxd, maxd - mind));

      // 4. 全程无总线违规
      chk("全程无总线违规", nviol === 0,
          $sformatf("nviol=%0d", nviol));

      if (n > 1)
        $display("DWELL_CYCLES=%0d", dwell[1]);
      else
        $display("DWELL_CYCLES=-1");

      $display("");
      $display("LED_FLOW SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail === 0)
        $display("LED_FLOW RESULT: PASS");
      else
        $display("LED_FLOW RESULT: FAIL (%0d)", nfail);
      $finish;
   end

endmodule
