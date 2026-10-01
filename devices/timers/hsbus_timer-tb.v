//=============================================================================
// devices/timers/hsbus_timer-tb.v —— 【组件测试】hsbus_timer 的单元测试
//
//   只例化 hsbus_timer（**单个通道**），不跑 CPU / 微码 / 汇编 / 北桥；
//   直接打它的 req_* 握手口。两个通道共用端口的验证在 hsbus_timer_pair-tb.v。
//
// ── 被测语义（以 hsbus_timer.v 的文件头为准）─────────────────────────────
//   +0x00 CTRL [0]EN [1]MODE(0=单次,1=周期) [2]IE [3]SRC(1=外部边沿) [4]EDGE
//   +0x04 LOAD   +0x08 COUNT（可读可写）   +0x0C STATUS [0]EXPIRED，W1C
//   * EN=1 才"走一步"：定时器模式每 clk 一步，计数器模式每个输入边沿一步
//   * 写 CTRL 让 EN 0→1 且 COUNT==0 时自动装载 LOAD
//   * 到期（COUNT 归零/重载那个 posedge）：置 EXPIRED、出 1 拍 tick；
//     周期模式重载 LOAD，单次模式停在 0 且 EN 自动清零
//   * irq = IE && EXPIRED（电平、粘滞到 W1C）；输入边沿本身**不出** tick
//
// ── 时序约定（本 tb 的全部测量都建立在这两条上）──────────────────────────
//   1) 单周期设备：req_ready 恒 1、req_done = req_valid，写在该 posedge 落地、
//      回读是组合的。所以"一次总线访问"= 从 negedge 驱动到下一个 negedge 撤销。
//   2) tick 是**寄存器输出**，在"COUNT 归零/重载"那个 posedge 拉高、下一拍落。
//      由此：定时器模式下写 CTRL 使能后第 LOAD 拍出 tick；写 COUNT=N 后第 N 拍
//      出 tick。tb 用 negedge 采 tick（此时该拍的非阻塞赋值都已稳定）并记拍号
//      cyc，于是"到期发生在第几拍"可以直接相减比较 —— 周期是不是 LOAD 拍，
//      是算出来的，不是靠眼睛看波形。
//
// ── 计数器模式的驱动约定 ─────────────────────────────────────────────────
//   cnt_in 由 tb 在 negedge 驱动，一个"边沿"= 低 2 拍 + 高 2 拍（send_rise），
//   边沿间隔 4 拍，远大于同步器需要的 2~3 拍。cnt-basic/cnt-accum/cnt-polarity/
//   cnt-gated 用它；cnt-fast-clk2 反过来**故意**每拍翻转（clk/2），用来钉住
//   这个结构的速度极限（见文件头限制 b）。
//
// ── 用法 ──────────────────────────────────────────────────────────────────
//   make timer_tb          # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
// 或手动（不依赖微码/汇编，任何目录都能跑）：
//   iverilog -g 2012 -s hsbus_timer_tb -o /tmp/hsbus_timer_tb.vvp \
//            devices/timers/hsbus_timer.v devices/timers/hsbus_timer-tb.v
//   vvp /tmp/hsbus_timer_tb.vvp +vcd=/tmp/hsbus_timer.vcd
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "TIMER SUMMARY: <pass>/24 PASS, <fail> FAIL"
//   结论: "TIMER RESULT: PASS" / "TIMER RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module hsbus_timer_tb;

   localparam integer NCHK = 24;

   // ---- 寄存器偏移 ----
   localparam [31:0] A_CTRL  = 32'h00,
                     A_LOAD  = 32'h04,
                     A_COUNT = 32'h08,
                     A_STAT  = 32'h0C;

   // ---- CTRL 常用组合（bit4=EDGE, bit3=SRC, bit2=IE, bit1=MODE, bit0=EN）----
   localparam [4:0]  CTL_STOP_ONE = 5'b00000,	// 停 / 单次 / 无中断 / 内部时钟
                     CTL_RUN_ONE  = 5'b00001,	// 跑 / 单次 / 定时器
                     CTL_STOP_PER = 5'b00010,	// 停 / 周期
                     CTL_RUN_PER  = 5'b00011,	// 跑 / 周期
                     CTL_RUN_PER_IE = 5'b00111,	// 跑 / 周期 / 允许中断
                     CTL_CNT_RISE = 5'b01001,	// 跑 / 单次 / 计数器 / 上升沿
                     CTL_CNT_FALL = 5'b11001,	// 跑 / 单次 / 计数器 / 下降沿
                     CTL_CNT_OFF  = 5'b01000;	// 停 / 单次 / 计数器 / 上升沿

   reg clk = 0;
   always #5 clk = ~clk;

   reg         rst = 1;
   reg         req_valid = 0;
   reg         req_we    = 0;
   reg  [31:0] req_addr  = 0;
   reg  [31:0] req_wdata = 0;
   reg         cnt_in    = 0;
   wire [31:0] req_rdata;
   wire        req_ready, req_done;
   wire        irq, tick;

   hsbus_timer dut(.clk(clk), .rst(rst),
                   .req_valid(req_valid), .req_we(req_we),
                   .req_addr(req_addr), .req_wdata(req_wdata),
                   .req_rdata(req_rdata), .req_ready(req_ready), .req_done(req_done),
                   .cnt_in(cnt_in),
                   .irq(irq), .tick(tick));

   //========================================================================
   // 监视器：自由拍号 + tick 事件（都在 negedge 采样，见文件头时序约定 2）
   //========================================================================
   integer cyc = 0;
   always @(posedge clk) cyc = cyc + 1;

   integer ntick = 0, last_tick_cyc = -1;
   always @(negedge clk)
     if (tick === 1'b1) begin
        ntick         = ntick + 1;
        last_tick_cyc = cyc;
     end

   integer npass = 0, nfail = 0, nerr = 0;

   // ---- 一次总线写：negedge 驱动，posedge 落地，下一个 negedge 撤销 ----
   // 返回时 cyc == 落地那拍的拍号（调用方可以拿它当"第 0 拍"）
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

   // ---- 一次总线读：negedge 驱动，组合回读，下一个 negedge 撤销 ----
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

   // ---- 等第 target 次 tick（停在"事件已计入监视器"的那个 negedge 之后）----
   task wait_ntick;
      input integer target;
      begin
         @(negedge clk); #1;
         while (ntick < target) begin
            @(negedge clk); #1;
         end
      end
   endtask

   // ---- 计数器模式：送 n 个上升沿（低 2 拍 → 高 2 拍），结束时把线放回低 ----
   // 收尾那一下是下降沿，cnt-* 用例都在上升沿模式，不受影响。
   task send_rise;
      input integer n;
      integer i;
      begin
         for (i = 0; i < n; i = i + 1) begin
            @(negedge clk); cnt_in = 1'b0;
            repeat (2) @(negedge clk);
            cnt_in = 1'b1;
            repeat (2) @(negedge clk);
         end
         cnt_in = 1'b0;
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
            $display("  PASS  %-18s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-18s %0s", nm, note);
         end
      end
   endtask

   // ---- 看门狗：卡住就别让 vvp 挂死 ----
   initial begin
      #400000;
      $display("TIMER SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail + 1);
      $display("TIMER RESULT: FAIL (timeout / 卡死)");
      $finish;
   end

   initial begin
      reg [8*256-1:0] vcdpath;
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "hsbus_timer.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0, hsbus_timer_tb);
   end

   initial begin : main
      reg [31:0] c, l, n, s, x1, x2;
      integer    nt0, cw, t1, t2, t3, n_pause, n_hold, npk;
      reg        hs_d1, hs_rdy, hs_d0;
      integer    i;

      $display("=== hsbus_timer: 单通道 32 位定时器/计数器单元测试 ===");

      // ── 复位 ──
      rst = 1; req_valid = 0; req_we = 0; req_addr = 0; req_wdata = 0; cnt_in = 0;
      repeat (4) @(posedge clk);
      rst = 0;
      repeat (2) @(posedge clk);

      // ── 1) 复位默认值（不是 x，且 tick/irq 都不许乱动）──
      bus_rd(A_CTRL, c); bus_rd(A_LOAD, l); bus_rd(A_COUNT, n); bus_rd(A_STAT, s);
      chk("reset-defaults",
          (c === 32'h0) && (l === 32'h0) && (n === 32'h0) && (s === 32'h0) &&
          (irq === 1'b0) && (tick === 1'b0) &&
          (req_ready === 1'b1) && (req_done === 1'b0),
          $sformatf("CTRL=%08X LOAD=%08X COUNT=%08X STATUS=%08X irq=%b tick=%b",
                    c, l, n, s, irq, tick));

      // ── 2) 寄存器回环（EN=0，所以 COUNT 不会被计数改动）──
      bus_wr(A_LOAD,  32'h0000_1234);
      bus_wr(A_COUNT, 32'h0000_5678);
      bus_wr(A_CTRL,  CTL_STOP_PER);
      bus_rd(A_CTRL, c); bus_rd(A_LOAD, l); bus_rd(A_COUNT, n);
      chk("reg-rw",
          (c === 32'h2) && (l === 32'h0000_1234) && (n === 32'h0000_5678),
          $sformatf("CTRL=0x%08X(期望2) LOAD=0x%08X(1234) COUNT=0x%08X(5678)", c, l, n));

      // ── 3) CTRL 保留位（bit31:5）：写 1 不进寄存器，且不把 EN 带起来 ──
      bus_wr(A_CTRL, 32'hFFFF_FFE2);	// 只有 bit1 是有效位
      bus_rd(A_CTRL, c); bus_rd(A_COUNT, n);
      chk("ctrl-reserved",
          (c === 32'h2) && (n === 32'h0000_5678),
          $sformatf("写 FFFF_FFE2 后 CTRL=0x%08X(期望2: 只留[4:0],且EN仍=0) COUNT=0x%08X(不应变)", c, n));

      // ── 4) 未实现偏移：读 0、写不别名到别的寄存器 ──
      bus_wr(A_LOAD, 32'hAAAA_0001);
      bus_wr(32'h10, 32'h5A5A_5A5A);	// addr[4:2]=4 未实现
      bus_wr(32'h1C, 32'h5A5A_5A5A);	// addr[4:2]=7 未实现
      bus_rd(32'h10, x1); bus_rd(32'h1C, x2);
      bus_rd(A_LOAD, l); bus_rd(A_COUNT, n);
      chk("hole-decode",
          (x1 === 32'h0) && (x2 === 32'h0) &&
          (l === 32'hAAAA_0001) && (n === 32'h0000_5678),
          $sformatf("读+0x10=0x%08X 读+0x1C=0x%08X 写它们后 LOAD=0x%08X COUNT=0x%08X", x1, x2, l, n));

      // ── 5) 单次基本时序：LOAD=5，使能后第 5 拍到期、EN 自动清、COUNT=0 ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'd5);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_ONE);	// EN 0→1 且 COUNT==0 → 自动装载 5
      cw = cyc;
      wait_ntick(nt0 + 1);
      t1 = last_tick_cyc;
      bus_rd(A_STAT, s); bus_rd(A_COUNT, n); bus_rd(A_CTRL, c);
      chk("oneshot-timeout",
          ((t1 - cw) === 5) && (s === 32'h1) && (n === 32'h0) &&
          (c[0] === 1'b0) && (ntick === nt0 + 1) && (irq === 1'b0),
          $sformatf("使能后第 %0d 拍到期(期望5) STATUS=0x%X COUNT=%0d EN=%b tick数=%0d",
                    t1 - cw, s, n, c[0], ntick - nt0));

      // ── 6) 单次到期后就停住：COUNT 保持 0，不再有 tick，标志粘滞 ──
      repeat (20) @(posedge clk);
      bus_rd(A_STAT, s); bus_rd(A_COUNT, n);
      chk("oneshot-stopped",
          (s === 32'h1) && (n === 32'h0) && (ntick === nt0 + 1),
          $sformatf("等 20 拍后 STATUS=0x%X COUNT=%0d tick数仍=%0d", s, n, ntick - nt0));

      // ── 7) 单次可重装：再写 EN=1 又跑一轮（COUNT==0 所以装 LOAD）──
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_ONE);
      cw = cyc;
      wait_ntick(nt0 + 1);
      t1 = last_tick_cyc;
      bus_rd(A_CTRL, c);
      chk("oneshot-rearm",
          (ntick === nt0 + 1) && ((t1 - cw) === 5) && (c[0] === 1'b0),
          $sformatf("重装后第 %0d 拍到期(期望5)、tick数=%0d、EN 又自动清(%b)",
                    t1 - cw, ntick - nt0, c[0]));

      // ── 8) 周期精度：LOAD=8，连续三个 tick 的间隔必须都是 8 拍 ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'd8);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_PER);
      cw = cyc;
      wait_ntick(nt0 + 1); t1 = last_tick_cyc;
      wait_ntick(nt0 + 2); t2 = last_tick_cyc;
      wait_ntick(nt0 + 3); t3 = last_tick_cyc;
      chk("period-8",
          ((t1 - cw) === 8) && ((t2 - t1) === 8) && ((t3 - t2) === 8),
          $sformatf("首个 %0d 拍、后续间隔 %0d / %0d 拍（都期望 8）",
                    t1 - cw, t2 - t1, t3 - t2));

      // ── 9) 周期模式：标志会一直挂着；IE=0 时 irq 必须为 0 ──
      bus_rd(A_STAT, s); bus_rd(A_CTRL, c);
      chk("period-flag",
          (s === 32'h1) && (c[0] === 1'b1) && (c[1] === 1'b1) &&
          (c[2] === 1'b0) && (irq === 1'b0),
          $sformatf("STATUS=0x%X CTRL=0x%X(EN/MODE/IE=%b%b%b) irq=%b（IE=0 → irq 必须 0）",
                    s, c, c[0], c[1], c[2], irq));

      // ── 10) IE 门控：挂起位还在时把 IE 置 1，irq 立刻高（电平、粘滞）──
      bus_wr(A_CTRL, CTL_RUN_PER_IE);	// EN 保持 1 → 不重装
      bus_rd(A_STAT, s); bus_rd(A_CTRL, c);
      chk("ie-gate",
          (s === 32'h1) && (c[0] === 1'b1) && (irq === 1'b1),
          $sformatf("置 IE=1 后 STATUS=0x%X EN=%b irq=%b（期望 1 / 1 / 1）", s, c[0], irq));

      // ── 11) 暂停：EN=0 后 COUNT 冻住，且不再产生 tick ──
      //     COUNT=12≠0 时写 EN=1 是"续跑"（不重装 LOAD）—— 顺便把语义 2 钉死
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd12);
      bus_wr(A_CTRL,  CTL_RUN_ONE);
      repeat (4) @(posedge clk);	// 跑几拍
      bus_wr(A_CTRL, CTL_STOP_ONE);	// 暂停
      bus_rd(A_COUNT, n_pause);
      npk = ntick;
      repeat (20) @(posedge clk);
      bus_rd(A_COUNT, n_hold);
      chk("pause-freeze",
          (n_pause !== 32'd0) && (n_hold === n_pause) && (ntick === npk),
          $sformatf("暂停时 COUNT=%0d，停 20 拍后 COUNT=%0d，tick 数 %0d→%0d（应完全不动）",
                    n_pause, n_hold, npk, ntick));

      // ── 12) 恢复：从冻住的值续跑，剩下的拍数正好等于冻住时的 COUNT ──
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_ONE);	// COUNT!=0 → 续跑
      cw = cyc;
      wait_ntick(nt0 + 1);
      t1 = last_tick_cyc;
      chk("resume-continue",
          ((t1 - cw) === n_pause) && (ntick === nt0 + 1),
          $sformatf("冻在 COUNT=%0d，恢复后第 %0d 拍到期（期望相等，证明是续跑不是重装）",
                    n_pause, t1 - cw));

      // ── 13) 标志粘滞：暂停/清场都不影响已挂起的标志，irq 仍高 ──
      bus_wr(A_CTRL, 5'b00110);		// 停 + 周期 + IE=1；EN 已 0，这里只是打开 IE
      bus_rd(A_STAT, s);
      chk("flag-sticky",
          (s === 32'h1) && (irq === 1'b1),
          $sformatf("STATUS=0x%X irq=%b（期望都还是 1：要写 0x0C 才清）", s, irq));

      // ── 14) W1C 只认 bit0：写 FFFF_FFFE 不该清标志 ──
      bus_wr(A_STAT, 32'hFFFF_FFFE);
      bus_rd(A_STAT, s);
      chk("w1c-only-bit0",
          (s === 32'h1) && (irq === 1'b1),
          $sformatf("写 FFFF_FFFE 后 STATUS=0x%X irq=%b（期望 1 / 1：bit0=0 不该清）", s, irq));

      // ── 15) W1C 生效：写 bit0=1 清标志，irq 随之落 ──
      bus_wr(A_STAT, 32'h0000_0001);
      bus_rd(A_STAT, s);
      chk("w1c-clear",
          (s === 32'h0) && (irq === 1'b0),
          $sformatf("写 0x0C=1 后 STATUS=0x%X irq=%b（期望 0 / 0）", s, irq));

      // ── 16) 运行中改写 COUNT：写 N 后第 N 拍到期（写优先，当拍不减）──
      bus_wr(A_CTRL,  CTL_STOP_PER);
      bus_wr(A_LOAD,  32'd100);		// 远离重载，保证观测到的是第一次到期
      bus_wr(A_COUNT, 32'd50);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_PER);	// COUNT!=0 → 从 50 开始倒数
      repeat (2) @(posedge clk);
      bus_wr(A_COUNT, 32'd3);		// 中途改成 3
      cw = cyc;
      wait_ntick(nt0 + 1);
      t1 = last_tick_cyc;
      chk("count-write-midrun",
          ((t1 - cw) === 3),
          $sformatf("写 COUNT=3 后第 %0d 拍到期（期望 3，且当拍不减）", t1 - cw));

      // ── 17) LOAD=0 的单次：立刻(1 拍)到期并自动停，不是"永远不停" ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'd0);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_ONE);
      cw = cyc;
      wait_ntick(nt0 + 1);
      t1 = last_tick_cyc;
      bus_rd(A_CTRL, c); bus_rd(A_COUNT, n); bus_rd(A_STAT, s);
      chk("load0-oneshot",
          ((t1 - cw) === 1) && (c[0] === 1'b0) && (n === 32'h0) &&
          (s === 32'h1) && (ntick === nt0 + 1),
          $sformatf("LOAD=0 单次：第 %0d 拍到期(期望1) EN=%b COUNT=%0d STATUS=0x%X tick数=%0d",
                    t1 - cw, c[0], n, s, ntick - nt0));

      // ── 18) LOAD=0 的周期：每拍都到期，且 EN 不会被自动清 ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_STAT,  32'h0000_0001);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'd0);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_RUN_PER);
      repeat (12) @(negedge clk);
      #1;
      npk = ntick;			// 先取拍数，再读寄存器（读寄存器本身要花 negedge）
      bus_rd(A_COUNT, n); bus_rd(A_CTRL, c);
      chk("load0-periodic",
          ((npk - nt0) >= 11) && ((npk - nt0) <= 12) &&
          (n === 32'h0) && (c[0] === 1'b1),
          $sformatf("跑 12 拍收到 %0d 个 tick（期望每拍一个：11~12）；COUNT=%0d EN=%b",
                    npk - nt0, n, c[0]));
      bus_wr(A_CTRL, CTL_STOP_ONE);	// 收尾：停
      bus_wr(A_STAT, 32'h0000_0001);

      // ── 19) 握手形状：req_done 与 req_valid 绑定，req_ready 恒 1 ──
      @(negedge clk);
      req_valid = 1'b1; req_we = 1'b0; req_addr = A_STAT;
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

      //====================================================================
      // 以下是**计数器模式**（CTRL.SRC=1）：输入边沿代替时钟当计数源
      //====================================================================

      // ── 20) 数 N 个脉冲：LOAD=3，第 3 个上升沿后到期、出一次 tick、自动停 ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'd3);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL, CTL_CNT_RISE);	// EN=1, SRC=1, 上升沿
      send_rise(3);
      wait_ntick(nt0 + 1);
      bus_rd(A_STAT, s); bus_rd(A_COUNT, n); bus_rd(A_CTRL, c);
      chk("cnt-basic",
          (ntick === nt0 + 1) && (s === 32'h1) && (n === 32'h0) &&
          (c[0] === 1'b0) && (c[3] === 1'b1),
          $sformatf("3 个上升沿后 tick 数=%0d(期望1) STATUS=0x%X COUNT=%0d EN=%b",
                    ntick - nt0, s, n, c[0]));

      // ── 21) 累计计数：LOAD=FFFF_FFFF，数 5 个边沿后 COUNT = FFFF_FFFA ──
      //     （先清掉用例 20 留下的标志，否则读 STATUS 会读到上一轮的残留）
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_STAT,  32'h0000_0001);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'hFFFF_FFFF);
      @(negedge clk); #1; nt0 = ntick;
      bus_wr(A_CTRL,  CTL_CNT_RISE);	// EN 0→1 且 COUNT==0 → 自动装 FFFF_FFFF
      send_rise(5);
      repeat (6) @(negedge clk);	// 等最后一个边沿的减法落地
      bus_rd(A_COUNT, n); bus_rd(A_STAT, s);
      chk("cnt-accum",
          (n === 32'hFFFF_FFFA) && (s === 32'h0) && (ntick === nt0),
          $sformatf("数 5 个边沿后 COUNT=0x%08X（期望 FFFF_FFFA，即 0xFFFFFFFF-5）STATUS=0x%X tick数=%0d",
                    n, s, ntick - nt0));

      // ── 22) 边沿极性：EDGE=1 时上升沿不计数、下降沿才计数 ──
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'hFFFF_FFFF);
      bus_wr(A_CTRL,  CTL_CNT_FALL);	// EN=1, SRC=1, 下降沿
      cnt_in = 1'b0; repeat (2) @(negedge clk);
      cnt_in = 1'b1; repeat (4) @(negedge clk);	// 只是一个上升沿
      bus_rd(A_COUNT, x1);
      cnt_in = 1'b0; repeat (4) @(negedge clk);	// 这个下降沿才该计数
      bus_rd(A_COUNT, x2);
      chk("cnt-polarity",
          (x1 === 32'hFFFF_FFFF) && (x2 === 32'hFFFF_FFFE),
          $sformatf("上升沿后 COUNT=0x%08X(期望不变) 下降沿后 COUNT=0x%08X(期望 -1)", x1, x2));

      // ── 23) EN 门控：EN=0 时输入边沿完全不计数 ──
      bus_wr(A_CTRL,  CTL_CNT_OFF);	// SRC=1 但 EN=0
      bus_wr(A_COUNT, 32'hFFFF_FFFF);
      send_rise(3);
      repeat (6) @(negedge clk);
      bus_rd(A_COUNT, n); bus_rd(A_CTRL, c);
      chk("cnt-gated",
          (n === 32'hFFFF_FFFF) && (c[0] === 1'b0),
          $sformatf("EN=0 时送 3 个边沿：COUNT=0x%08X（期望不变）EN=%b", n, c[0]));

      // ── 24) 速度极限：输入每拍翻转（clk/2），每个上升沿都必须计到 ──
      //     ⚠ 这是**极限**，文件头限制 b 里保守建议 ≤ clk/4；这个用例就是拿来
      //       把极限钉住的 —— 哪天有人动了同步器，这里会先红。
      bus_wr(A_CTRL,  CTL_STOP_ONE);
      bus_wr(A_COUNT, 32'd0);
      bus_wr(A_LOAD,  32'hFFFF_FFFF);
      bus_wr(A_CTRL,  CTL_CNT_RISE);
      cnt_in = 1'b0; repeat (2) @(negedge clk);
      for (i = 0; i < 10; i = i + 1) begin	// 10 次翻转 = 5 个上升沿
         @(negedge clk); cnt_in = ~cnt_in;
      end
      repeat (6) @(negedge clk);
      bus_rd(A_COUNT, n);
      chk("cnt-fast-clk2",
          (n === 32'hFFFF_FFFA),
          $sformatf("clk/2 输入 5 个上升沿后 COUNT=0x%08X（期望 FFFF_FFFA：一个都不能丢）", n));

      $display("TIMER SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail);
      if ((nfail == 0) && (nerr == 0))
        $display("TIMER RESULT: PASS");
      else
        $display("TIMER RESULT: FAIL (%0d/%0d 项不符, %0d 条 tb 自查错误)", nfail, NCHK, nerr);
      $finish;
   end

endmodule
