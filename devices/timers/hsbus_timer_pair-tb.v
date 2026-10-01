//=============================================================================
// devices/timers/hsbus_timer_pair-tb.v —— 【组件测试】hsbus_timer_pair 的单元测试
//
//   验证"**两个通道共用一个握手总线端口**"这件事本身，以及两个通道之间的隔离：
//     * 地址映射：+0x00..+0x0C 通道 0 / +0x10..+0x1C 通道 1 / +0x20..+0x3C 空槽
//     * 通道间隔离：写一个通道不碰另一个；一个通道跑/停/中断不影响另一个
//     * 两通道**同时以不同周期**运行（各自 tick 间隔独立）
//     * 一个通道做定时器、另一个做计数器**同时**工作（就是频率计的形状）
//     * 空槽读 0、写忽略，绝不别名回通道 0
//   单通道本身的语义（24 项）在 hsbus_timer-tb.v 里，这里不重复。
//
// ── 通道的 CTRL 位（与 hsbus_timer.v 一致）──
//   [0]EN [1]MODE(0=单次,1=周期) [2]IE [3]SRC(1=外部边沿) [4]EDGE(1=下降沿)
//
// ── 用法 ──────────────────────────────────────────────────────────────────
//   make timer_pair_tb     # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
// 或手动：
//   iverilog -g 2012 -s hsbus_timer_pair_tb -o /tmp/hs_pair.vvp \
//            devices/timers/hsbus_timer.v devices/timers/hsbus_timer_pair.v \
//            devices/timers/hsbus_timer_pair-tb.v
//   vvp /tmp/hs_pair.vvp +vcd=/tmp/hsbus_timer_pair.vcd
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "TIMERPAIR SUMMARY: <pass>/12 PASS, <fail> FAIL"
//   结论: "TIMERPAIR RESULT: PASS" / "TIMERPAIR RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module hsbus_timer_pair_tb;

   localparam integer NCHK = 12;

   // ---- 通道 0 的寄存器偏移 ----
   localparam [31:0] A0_CTRL = 32'h00, A0_LOAD = 32'h04,
                     A0_CNT  = 32'h08, A0_STAT = 32'h0C;
   // ---- 通道 1 的寄存器偏移 ----
   localparam [31:0] A1_CTRL = 32'h10, A1_LOAD = 32'h14,
                     A1_CNT  = 32'h18, A1_STAT = 32'h1C;

   // ---- 空槽 ----
   localparam [31:0] A_HOLE0 = 32'h20, A_HOLE1 = 32'h3C;

   localparam [4:0]  CTL_STOP      = 5'b00000,
                     CTL_RUN       = 5'b00001,	// 跑 / 单次 / 定时器
                     CTL_STOP_PER  = 5'b00010,
                     CTL_RUN_PER   = 5'b00011,	// 跑 / 周期 / 无中断
                     CTL_RUN_PER_IE= 5'b00111,	// 跑 / 周期 / 允许中断
                     CTL_CNT_RISE  = 5'b01001;	// 跑 / 单次 / 计数器 / 上升沿

   reg clk = 0;
   always #5 clk = ~clk;

   reg         rst = 1;
   reg         req_valid = 0;
   reg         req_we    = 0;
   reg  [31:0] req_addr  = 0;
   reg  [31:0] req_wdata = 0;
   reg         cnt_in0   = 0;
   reg         cnt_in1   = 0;
   wire [31:0] req_rdata;
   wire        req_ready, req_done;
   wire        irq0, irq1, tick0, tick1;

   hsbus_timer_pair dut(.clk(clk), .rst(rst),
                        .req_valid(req_valid), .req_we(req_we),
                        .req_addr(req_addr), .req_wdata(req_wdata),
                        .req_rdata(req_rdata), .req_ready(req_ready), .req_done(req_done),
                        .cnt_in0(cnt_in0), .cnt_in1(cnt_in1),
                        .irq0(irq0), .irq1(irq1), .tick0(tick0), .tick1(tick1));

   //========================================================================
   // 监视器：拍号 + 两个通道各自的 tick 事件
   //========================================================================
   integer cyc = 0;
   always @(posedge clk) cyc = cyc + 1;

   integer ntick0 = 0, ntick1 = 0, last0 = -1, last1 = -1;
   reg     chk_int = 1'b0;	// 打开后统计 ch0 相邻 tick 的间隔（用例 5 用）
   integer bad_int = 0;		// 间隔 != 8 的次数
   always @(negedge clk) begin
      if (tick0 === 1'b1) begin
         if (chk_int && (last0 >= 0) && ((cyc - last0) !== 8)) bad_int = bad_int + 1;
         ntick0 = ntick0 + 1; last0 = cyc;
      end
      if (tick1 === 1'b1) begin ntick1 = ntick1 + 1; last1 = cyc; end
   end

   integer npass = 0, nfail = 0, nerr = 0;

   task bus_wr;
      input [31:0] a;
      input [31:0] d;
      begin
         @(negedge clk);
         req_valid = 1'b1; req_we = 1'b1; req_addr = a; req_wdata = d;
         @(posedge clk); #1;
         if (req_done !== 1'b1) begin
            nerr = nerr + 1;
            $display("  [TB-ERR] 写事务中 req_done 没拉高 (addr=0x%08X)", a);
         end
         @(negedge clk);
         req_valid = 1'b0;
      end
   endtask

   task bus_rd;
      input  [31:0] a;
      output [31:0] d;
      begin
         @(negedge clk);
         req_valid = 1'b1; req_we = 1'b0; req_addr = a;
         #1;
         d = req_rdata;
         if (req_done !== 1'b1) begin
            nerr = nerr + 1;
            $display("  [TB-ERR] 读事务中 req_done 没拉高 (addr=0x%08X)", a);
         end
         @(negedge clk);
         req_valid = 1'b0;
      end
   endtask

   task wait_ntick0;
      input integer target;
      begin
         @(negedge clk); #1;
         while (ntick0 < target) begin @(negedge clk); #1; end
      end
   endtask

   task wait_ntick1;
      input integer target;
      begin
         @(negedge clk); #1;
         while (ntick1 < target) begin @(negedge clk); #1; end
      end
   endtask

   // 给通道 1 送 n 个上升沿（低 2 拍 → 高 2 拍），结束时放回低
   task send_rise1;
      input integer n;
      integer i;
      begin
         for (i = 0; i < n; i = i + 1) begin
            @(negedge clk); cnt_in1 = 1'b0;
            repeat (2) @(negedge clk);
            cnt_in1 = 1'b1;
            repeat (2) @(negedge clk);
         end
         cnt_in1 = 1'b0;
         repeat (2) @(negedge clk);
      end
   endtask

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-22s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-22s %0s", nm, note);
         end
      end
   endtask

   initial begin
      #400000;
      $display("TIMERPAIR SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail + 1);
      $display("TIMERPAIR RESULT: FAIL (timeout / 卡死)");
      $finish;
   end

   initial begin
      reg [8*256-1:0] vcdpath;
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "hsbus_timer_pair.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0, hsbus_timer_pair_tb);
   end

   initial begin : main
      reg [31:0] c0, c1, l0, l1, n0, n1, s0, s1, x0, x1v;
      integer    q0, q1, k1, cw, a0, b0, c0t, a1, b1, c1t, na0, nb0;
      reg        hs_d1, hs_rdy, hs_d0;

      $display("=== hsbus_timer_pair: 两通道共用总线口单元测试 ===");

      rst = 1; req_valid = 0; req_we = 0; req_addr = 0; req_wdata = 0;
      cnt_in0 = 0; cnt_in1 = 0;
      repeat (4) @(posedge clk);
      rst = 0;
      repeat (2) @(posedge clk);

      // ── 1) 复位默认值：两个通道都是 0，空槽也读 0 ──
      bus_rd(A0_CTRL, c0); bus_rd(A0_CNT, n0);
      bus_rd(A1_CTRL, c1); bus_rd(A1_CNT, n1);
      bus_rd(A_HOLE0, x0);
      chk("reset-defaults",
          (c0 === 32'h0) && (n0 === 32'h0) && (c1 === 32'h0) && (n1 === 32'h0) &&
          (x0 === 32'h0) && (irq0 === 1'b0) && (irq1 === 1'b0) &&
          (tick0 === 1'b0) && (tick1 === 1'b0) &&
          (req_ready === 1'b1) && (req_done === 1'b0),
          $sformatf("ch0 CTRL=%08X COUNT=%08X | ch1 CTRL=%08X COUNT=%08X | +0x20=%08X",
                    c0, n0, c1, n1, x0));

      // ── 2) 通道隔离（读写）：写 ch1 不能碰 ch0 ──
      bus_wr(A0_LOAD, 32'h1111_1111);
      bus_wr(A1_LOAD, 32'h2222_2222);
      bus_wr(A1_CNT,  32'h0000_0005);
      bus_wr(A0_CTRL, CTL_STOP_PER);
      bus_rd(A0_LOAD, l0); bus_rd(A1_LOAD, l1);
      bus_rd(A0_CNT,  n0); bus_rd(A1_CNT,  n1);
      bus_rd(A0_CTRL, c0);
      chk("isolate-rw",
          (l0 === 32'h1111_1111) && (l1 === 32'h2222_2222) &&
          (n0 === 32'h0) && (n1 === 32'h5) && (c0 === 32'h2),
          $sformatf("LOAD0=%08X LOAD1=%08X COUNT0=%0d COUNT1=%0d（各归各的，EN=0 时 COUNT 不动）",
                    l0, l1, n0, n1));

      // ── 3) 空槽：读 0、写忽略，绝不别名回通道 0 ──
      bus_wr(A_HOLE0, 32'hDEAD_BEEF);
      bus_wr(A_HOLE1, 32'hDEAD_BEEF);
      bus_rd(A_HOLE0, x0); bus_rd(A_HOLE1, x1v);
      bus_rd(A0_CTRL, c0); bus_rd(A0_LOAD, l0);
      chk("hole-decode",
          (x0 === 32'h0) && (x1v === 32'h0) &&
          (c0 === 32'h2) && (l0 === 32'h1111_1111),
          $sformatf("读+0x20=%08X 读+0x3C=%08X；写它们后 ch0 CTRL=%08X LOAD=%08X（应纹丝不动）",
                    x0, x1v, c0, l0));

      // ── 4) 通道 1 做计数器：送 3 个上升沿后到期、自动停 ──
      bus_wr(A1_CTRL, CTL_STOP);
      bus_wr(A1_CNT,  32'd0);
      bus_wr(A1_LOAD, 32'd3);
      @(negedge clk); #1; q1 = ntick1;
      bus_wr(A1_CTRL, CTL_CNT_RISE);
      send_rise1(3);
      wait_ntick1(q1 + 1);
      bus_rd(A1_STAT, s1); bus_rd(A1_CNT, n1); bus_rd(A1_CTRL, c1);
      chk("ch1-counter",
          (ntick1 === q1 + 1) && (s1 === 32'h1) && (n1 === 32'h0) &&
          (c1[0] === 1'b0) && (c1[3] === 1'b1),
          $sformatf("ch1 数 3 个边沿：tick 数=%0d STATUS=0x%X COUNT=%0d EN=%b SRC=%b",
                    ntick1 - q1, s1, n1, c1[0], c1[3]));

      // ── 5) 通道 0 的周期不被 ch1 的总线读写/边沿扰动（隔离的硬证据）──
      //     做法：打开"间隔检查器"，然后在 ch0 跑着的时候去折腾 ch1；活动期间
      //     和之后的**每一个**间隔都必须是 8 拍（bad_int 记违规次数）。
      bus_wr(A0_CTRL, CTL_STOP);
      bus_wr(A0_CNT,  32'd0);
      bus_wr(A0_LOAD, 32'd8);
      #1; last0 = -1; bad_int = 0; chk_int = 1'b1;
      q0 = ntick0;
      bus_wr(A0_CTRL, CTL_RUN_PER);
      send_rise1(4);			// ch1 已停，这些边沿不该有任何效果
      bus_rd(A1_CNT, n1);
      wait_ntick0(q0 + 4);
      chk_int = 1'b0;
      chk("ch0-undisturbed",
          (bad_int === 0) && (ntick0 >= q0 + 4),
          $sformatf("ch0 周期 8：活动中+活动后共 %0d 个 tick 间隔，违规（≠8）%0d 个 —— 期间一直夹着 ch1 的总线读写与 4 个边沿",
                    ntick0 - q0, bad_int));

      // ── 6) 两通道**同时**以不同周期跑：4 拍与 6 拍，互不干扰 ──
      bus_wr(A0_CTRL, CTL_STOP); bus_wr(A0_CNT, 32'd0); bus_wr(A0_LOAD, 32'd4);
      bus_wr(A1_CTRL, CTL_STOP); bus_wr(A1_CNT, 32'd0); bus_wr(A1_LOAD, 32'd6);
      @(negedge clk); #1; q0 = ntick0; q1 = ntick1;
      bus_wr(A0_CTRL, CTL_RUN_PER);
      bus_wr(A1_CTRL, CTL_RUN_PER);
      wait_ntick0(q0 + 1); a0 = last0;
      wait_ntick1(q1 + 1); a1 = last1;
      wait_ntick0(q0 + 2); b0 = last0;
      wait_ntick1(q1 + 2); b1 = last1;
      wait_ntick0(q0 + 3); c0t = last0;
      wait_ntick1(q1 + 3); c1t = last1;
      chk("period-pair",
          ((b0 - a0) === 4) && ((c0t - b0) === 4) &&
          ((b1 - a1) === 6) && ((c1t - b1) === 6),
          $sformatf("ch0 间隔 %0d/%0d（期望 4）；ch1 间隔 %0d/%0d（期望 6），同时跑",
                    b0 - a0, c0t - b0, b1 - a1, c1t - b1));

      // ── 7) irq 各归各的：ch0 开 IE、ch1 不开 → 只有 irq0 高（两边标志都挂着）──
      bus_wr(A0_CTRL, CTL_RUN_PER_IE);
      bus_wr(A1_CTRL, CTL_RUN_PER);		// ch1: IE=0
      repeat (2) @(posedge clk);
      bus_rd(A0_STAT, s0); bus_rd(A1_STAT, s1);
      chk("irq-independent",
          (s0[0] === 1'b1) && (s1[0] === 1'b1) && (irq0 === 1'b1) && (irq1 === 1'b0),
          $sformatf("ch0 STATUS=%X irq0=%b；ch1 STATUS=%X irq1=%b（两边都挂标志，IE 各管各的）",
                    s0, irq0, s1, irq1));

      // ── 8) 清 ch0 的标志不影响 ch1（先暂停 ch0，避免边读边被新 tick 置回）──
      bus_wr(A0_CTRL, 5'b00110);	// ch0 停，保留 IE
      bus_wr(A0_STAT, 32'h0000_0001);
      bus_rd(A0_STAT, s0); bus_rd(A1_STAT, s1);
      chk("irq-clear-independent",
          (s0[0] === 1'b0) && (irq0 === 1'b0) && (s1[0] === 1'b1),
          $sformatf("清 ch0 后 ch0 STATUS=%X irq0=%b；ch1 STATUS=%X（应仍挂着）", s0, irq0, s1));

      // ── 9) 反过来说：ch1 打开 IE，挂起位立刻产生 irq1，而 irq0 仍是 0 ──
      bus_wr(A1_CTRL, 5'b00111);	// ch1 跑 + IE（EN 保持 1，不重装）
      repeat (2) @(posedge clk);
      chk("irq-ch1",
          (irq1 === 1'b1) && (irq0 === 1'b0),
          $sformatf("ch1 开 IE → irq1=%b；ch0 已清已停 → irq0=%b", irq1, irq0));

      // ── 10) 暂停隔离：ch0 冻住，ch1 照跑 ──
      bus_rd(A0_CNT, na0);
      k1 = ntick1;
      repeat (20) @(posedge clk);
      bus_rd(A0_CNT, nb0);
      chk("pause-independent",
          (nb0 === na0) && (ntick1 >= k1 + 3),
          $sformatf("ch0 停着 20 拍 COUNT %0d→%0d（应不变）；同时期 ch1 tick 数 +%0d（周期 6，期望 ≥3）",
                    na0, nb0, ntick1 - k1));

      // ── 11) 定时 + 计数**同时**工作（频率计的形状）：ch0 周期跑，ch1 数 7 个边沿 ──
      bus_wr(A0_CTRL, CTL_STOP); bus_wr(A0_CNT, 32'd0); bus_wr(A0_LOAD, 32'd8);
      bus_wr(A1_CTRL, CTL_STOP); bus_wr(A1_CNT, 32'd0); bus_wr(A1_LOAD, 32'hFFFF_FFFF);
      @(negedge clk); #1; q0 = ntick0;
      bus_wr(A0_CTRL, CTL_RUN_PER);	// 闸门：周期 8 的定时器
      bus_wr(A1_CTRL, CTL_CNT_RISE);	// 计数：上升沿
      send_rise1(7);
      repeat (6) @(negedge clk);
      bus_rd(A1_CNT, n1); bus_rd(A0_CNT, n0);
      chk("timer+counter",
          (n1 === 32'hFFFF_FFF8) && (ntick0 >= q0 + 3),
          $sformatf("ch1 数 7 个边沿 → COUNT=0x%08X（期望 FFFFFF F8）；同时 ch0 出了 %0d 个 tick（周期 8，期望 ≥3）",
                    n1, ntick0 - q0));

      // ── 12) 握手形状：共享端口上 done 与 valid 绑定，ready 恒 1 ──
      @(negedge clk);
      req_valid = 1'b1; req_we = 1'b0; req_addr = A0_STAT;
      #1;
      hs_d1 = req_done; hs_rdy = req_ready;
      @(negedge clk);
      req_valid = 1'b0;
      #1;
      hs_d0 = req_done;
      chk("handshake",
          (hs_d1 === 1'b1) && (hs_rdy === 1'b1) && (hs_d0 === 1'b0),
          $sformatf("valid=1 → done=%b/ready=%b；valid=0 → done=%b（期望 1/1 → 0）",
                    hs_d1, hs_rdy, hs_d0));

      $display("TIMERPAIR SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail);
      if ((nfail == 0) && (nerr == 0))
        $display("TIMERPAIR RESULT: PASS");
      else
        $display("TIMERPAIR RESULT: FAIL (%0d/%0d 项不符, %0d 条 tb 自查错误)", nfail, NCHK, nerr);
      $finish;
   end

endmodule
