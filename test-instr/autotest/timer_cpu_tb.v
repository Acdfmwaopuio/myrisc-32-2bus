//=============================================================================
// timer_cpu_tb.v -- 【CPU 级定时器测试】走完整 SoC + 微码，验证定时器的接线
//                   （配合 timer_cpu.asm；用法见同目录 run_timer_cpu.sh）
//
// 和 devices/timers/ 那两个组件 tb 的分工：
//   * hsbus_timer-tb.v / hsbus_timer_pair-tb.v：钉死**定时器自己的语义**
//     （周期、单次、W1C、计数器模式……），不跑 CPU、不碰北桥。
//   * 本 tb：钉死**接线**。定时器的语义在这里一律用最简单的"单次+IE"，
//     要证明的是这条链子整条通：
//        通道 0/1 的 MMIO（0xFFFF_EC00 / +0x10）
//          -> 北桥 d10（MMIO 槽 27）
//            -> irq0/irq1
//              -> intr_ctrl 的中断 0/1
//                -> CPU 进入 + iret 返回
//
// ⚠ 本 tb **不驱动 exti**（恒 0），所以中断只可能来自定时器。这条很重要：
//   irq0/irq1 在 soc_v2.v 里是 `exti[0]|timer_irq0` 那样**或**上去的，
//   不驱动 exti 还能收到中断，才说明定时器那一侧真的接上了。
//
// 判据（12 项）
//   ── 中断阶段：两个通道的 MMIO 与 irq 接线 ──
//   1 reg-load0   ch0 LOAD 读回 20：说明 0xFFFF_EC04 落到了 ch0
//   2 reg-load1   ch1 LOAD 读回 120：说明 0xFFFF_EC14 落到了 ch1（通道选择位对）
//   3 ch0-isr     mem[0x300] == 0xAA：通道 0 的中断进到了 CPU
//   4 ch1-isr     mem[0x304] == 0xBB：通道 1 的中断进到了 CPU
//   5 irq0-line   nb_irq_lines[0] 曾经拉高过（定时器 -> 机器的 irq0）
//   6 irq1-line   nb_irq_lines[1] 曾经拉高过（定时器 -> 机器的 irq1）
//   7 ch0-onestop 单次到期后 EN 自动清零、且 ISR 的 W1C 生效（flag=0）
//   8 done        r15 == 0x5A：两个中断都进入并 iret 成功
//   ── 计数阶段：gpio[0] -> IDR -> 反相 -> 定时器（只有整机级能测到它）──
//   9 cnt-src     通道 0 的 CTRL.SRC==1：确实被切成了计数器模式
//  10 cnt-hold    **按住不放期间计数不增加**：证明 EDGE=1 数的是"松开"那一下
//  11 cnt-final   松开那一刻计入第 6 个：数的边沿确实落在"释放"上
//  12 cnt-prog    程序自己读回的 COUNT 与 tb 的观测一致（0xFFFFFFF9）
//
// tb 对 gpio 的建模（关键）：这里那个 `pullup` 代表**板外**必须提供的高电平
//   （两份 .cst 都刻意不使能内部上拉 —— 理由见那里的注释；要用计数器就得自己
//   上拉）。不给它，软件把 ODR 写 1 释放引脚之后引脚悬空、IDR 读到 z，
//   计数器既数不清也没法判断极性。外部事件 = "拉低 8 拍 + 释放 8 拍"。
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "TIMER_CPU SUMMARY: <pass>/12 PASS, <fail> FAIL"
//   结论: "TIMER_CPU RESULT: PASS" / "TIMER_CPU RESULT: FAIL (...)"
//   run_timer_cpu.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module timer_cpu_tb;

   localparam integer N        = 12;
   localparam [31:0]  MARK     = 32'h0000005A;   // timer_cpu.asm 末尾的 marker (r15)
   localparam [31:0]  EV0      = 32'h00000300;   // ISR0 证据字
   localparam [31:0]  EV1      = 32'h00000304;   // ISR1 证据字
   localparam [31:0]  EVCNT    = 32'h00000308;   // 计数器阶段程序读回的 COUNT
   localparam [31:0]  RDY      = 32'h000003F0;   // 握手：程序已配好计数器
   localparam [31:0]  DN       = 32'h000003F4;   // 握手：tb 脉冲发完
   localparam [31:0]  LOAD0     = 32'd20;
   localparam [31:0]  LOAD1     = 32'd120;
   localparam [31:0]  CNT_0     = 32'hFFFF_FFFF; // 计数起点（累计模式）
   localparam integer NPULSE    = 5;             // 完整事件个数
   localparam [31:0]  CNT_HOLD  = CNT_0 - NPULSE;        // 按住期间：0xFFFFFFFA
   localparam [31:0]  CNT_FINAL = CNT_0 - NPULSE - 1;    // 松开后：0xFFFFFFF9
   localparam integer MAXC     = 40000;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   // exti **故意恒 0**：本 tb 里唯一的中断源必须是定时器
   reg [4:0] exti = 5'b00000;

   // ---- gpio 的板级模型 ----
   // "板外上拉"（代表外部上拉电阻）+ 一个"外部驱动"：drv_lo=1 时把 gpio[0]
   // 强拉低（= 事件按下），否则放手（z）让上拉把它拉回高（= 空闲）。
   // gpio_reg 自己那个三态门
   // （ODR=0 时强拉低）也挂在同一根线上，正好一起验证"先释放再使能"的顺序。
   wire [7:0] gpio;
   reg        drv_lo = 1'b0;
   pullup (gpio[0]);
   pullup (gpio[1]);
   assign gpio[0] = drv_lo ? 1'b0 : 1'bz;

   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(exti), .gpio(gpio));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc;
   integer         npass, nfail;
   integer         timed_out;
   reg             seen_irq0 = 0, seen_irq1 = 0, seen_tick0 = 0;
   reg             saw_ready = 0;			// 见到程序"计数器已就绪"的握手字
   reg [31:0]      cnt_hold, cnt_final, cnt_prog;	// 计数阶段的三个观测值

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   function [31:0] memw;
      input [15:0] a;
      begin
         memw = {ramb(a+3), ramb(a+2), ramb(a+1), ramb(a)};
      end
   endfunction

   // tb 写一个字进 RAM（当握手用：程序在轮询它）
   task mem_poke;
      input [15:0] a;
      input [31:0] d;
      begin
         soc.mem.ram.mem[a[15:2]] = d;
      end
   endtask

   // 一个"外部事件"：把 gpio[0] 拉低 8 拍（按下）、再释放 8 拍（松开）
   task pulse_gpio0;
      begin
         @(negedge clk); drv_lo = 1'b1;
         repeat (8) @(negedge clk);
         drv_lo = 1'b0;
         repeat (8) @(negedge clk);
      end
   endtask

   // ---- 观察：中断线真的被定时器拉高过吗；tick 有没有活 ----
   always @(posedge clk) begin
      if (soc.nb_irq_lines[0] === 1'b1) seen_irq0 <= 1'b1;
      if (soc.nb_irq_lines[1] === 1'b1) seen_irq1 <= 1'b1;
      if (soc.timer_tick0      === 1'b1) seen_tick0 <= 1'b1;
   end

   // ---- 阶段 1 的"单次自动停 + W1C"证据，必须**当场 latch** ----
   // 因为阶段 2 会把通道 0 重新使能成计数器（EN 又变 1），到测试末尾再去读
   // 就看不到阶段 1 的状态了。所以在跑的时候就盯住：
   //   seen_onestop     : 还处于定时器模式(SRC=0) 且 flag=1 且 EN 已被硬件自动清 0
   //   seen_flag_clear  : 之后（同一个模式里）flag 又变回 0 = ISR 的写 1 清生效
   reg seen_onestop = 0, seen_flag_clear = 0;
   always @(posedge clk) begin
      if ((soc.tp.u_ch0.ctrl[3] === 1'b0) &&
          (soc.tp.u_ch0.flag  === 1'b1) &&
          (soc.tp.u_ch0.ctrl[0] === 1'b0))
        seen_onestop <= 1'b1;
      if (seen_onestop &&
          (soc.tp.u_ch0.ctrl[3] === 1'b0) &&
          (soc.tp.u_ch0.flag  === 1'b0))
        seen_flag_clear <= 1'b1;
   end

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-12s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-12s %0s", nm, note);
         end
      end
   endtask

   // ---- 波形：只导关键信号（定时器 + 中断通路），不导 64KB SRAM/微码 BRAM ----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "timer_cpu.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         timer_cpu_tb.clk, timer_cpu_tb.rst, timer_cpu_tb.exti,
         timer_cpu_tb.soc.cu.pc_pointing,
         timer_cpu_tb.soc.cu.isr_running,
         timer_cpu_tb.soc.nb_irq_lines,
         timer_cpu_tb.soc.ic.irqs,
         timer_cpu_tb.soc.ic.isr_en,
         // 定时器本体（出问题主要看这几组）
         timer_cpu_tb.soc.timer_irq0,
         timer_cpu_tb.soc.timer_irq1,
         timer_cpu_tb.soc.timer_tick0,
         timer_cpu_tb.soc.timer_tick1,
         timer_cpu_tb.soc.tp.u_ch0.ctrl,
         timer_cpu_tb.soc.tp.u_ch0.load,
         timer_cpu_tb.soc.tp.u_ch0.count,
         timer_cpu_tb.soc.tp.u_ch0.flag,
         timer_cpu_tb.soc.tp.u_ch1.ctrl,
         timer_cpu_tb.soc.tp.u_ch1.load,
         timer_cpu_tb.soc.tp.u_ch1.count,
         timer_cpu_tb.soc.tp.u_ch1.flag,
         // 计数输入这条路（gpio -> IDR -> 反相 -> 定时器）
         timer_cpu_tb.gpio,
         timer_cpu_tb.drv_lo,
         timer_cpu_tb.soc.gpio_idr,
         timer_cpu_tb.soc.tp.u_ch0.cnt_sync);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "timer_cpu.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)	// block0 只有 16K = 4096 字
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      string note;
      npass = 0; nfail = 0; cyc = 0;

      $display("=== timer_cpu: 定时器 MMIO + irq0/irq1 的 CPU 级端到端测试 ===");
      $display("    镜像 %0s（exti 恒 0，中断只可能来自定时器）", hexpath);

      wait (rst == 0);

      // ═══ 阶段 A：等程序进入"计数器阶段" ═══
      // 程序在配好 gpio[0]（释放）和通道 0（计数器模式）之后写这个握手字，
      // 然后开始轮询 0x3F4 等我们发脉冲。
      while ((memw(RDY[15:0]) !== 32'h000000E1) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      saw_ready = (memw(RDY[15:0]) === 32'h000000E1);

      // ═══ 阶段 B：外部事件 —— gpio[0] 上发 NPULSE 个"拉低+释放" ═══
      // 极性判据全在这里：
      //   * 每发一个**完整**事件，计数器应当 **+1**（无论 EDGE 配哪条沿）；
      //   * 然后**按住不放**再观察：本用例配的是 EDGE=1（数 ~idr 的下跳沿，
      //     也就是引脚的"松开"），所以按住期间计数必须**不动**；
      //   * 松开那一刻才 +1。
      // 这三步合起来才能把"反相 + 数哪条沿"钉死 —— 只数完整脉冲的话，
      // EDGE=0 和 EDGE=1 的结果是一样的，测了等于没测。
      cnt_hold  = 32'hDEAD_BEEF;		// 没跑到就保持哨兵值
      cnt_final = 32'hDEAD_BEEF;
      if (saw_ready) begin
         for (i = 0; i < NPULSE; i = i + 1)
            pulse_gpio0();

         @(negedge clk); drv_lo = 1'b1;		// 第 6 个事件：按住不放
         repeat (20) @(negedge clk);
         cnt_hold = soc.tp.u_ch0.count;		// 按住期间（期望 = 5 个）

         drv_lo = 1'b0;				// 松开
         repeat (20) @(negedge clk);
         cnt_final = soc.tp.u_ch0.count;	// 松开之后（期望 = 6 个）

         mem_poke(DN[15:0], 32'h000000E2);	// 告诉程序"脉冲发完了"
      end

      // ═══ 阶段 C：等 marker（程序读完 COUNT 并落盘之后才写）═══
      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (soc.cu.rf.u_ram.mem[15] !== MARK);

      if (!saw_ready)
        $display("  !! 程序从未写出计数器阶段的握手字（0x3F0 != 0xE1）：中断阶段可能就没跑通");
      else if (timed_out)
        $display("  !! 未在 %0d 拍内出现 marker 0x5A（中断没进来 / 没返回 / 卡在轮询）", MAXC);
      else
        $display("    marker (r15=0x%02X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      $display("    通道 0: CTRL=0x%02X LOAD=%0d COUNT=0x%08X flag=%b",
               soc.tp.u_ch0.ctrl, soc.tp.u_ch0.load,
               soc.tp.u_ch0.count, soc.tp.u_ch0.flag);
      $display("    通道 1: CTRL=0x%02X LOAD=%0d COUNT=0x%08X flag=%b",
               soc.tp.u_ch1.ctrl, soc.tp.u_ch1.load,
               soc.tp.u_ch1.count, soc.tp.u_ch1.flag);
      $display("    中断线: irq0见过=%b irq1见过=%b | ic.irqs=%b isr_en=%b",
               seen_irq0, seen_irq1, soc.ic.irqs, soc.ic.isr_en);
      $display("    证据字: mem[0x300]=0x%08X mem[0x304]=0x%08X | tick0见过=%b",
               memw(EV0[15:0]), memw(EV1[15:0]), seen_tick0);
      $display("    计数阶段: 握手=%b 按住中=0x%08X 松开后=0x%08X 程序读回=0x%08X",
               saw_ready, cnt_hold, cnt_final, memw(EVCNT[15:0]));
      $display("    计数输入: gpio[0]=%b idr[0]=%b ~idr[0]=%b（外部驱动 drv_lo=%b）",
               gpio[0], soc.gpio_idr[0], ~soc.gpio_idr[0], drv_lo);
      $display("    寄存器: r13=%08X r14=%08X r15=%08X",
               soc.cu.rf.u_ram.mem[13], soc.cu.rf.u_ram.mem[14], soc.cu.rf.u_ram.mem[15]);

      chk("reg-load0",
          (soc.tp.u_ch0.load === LOAD0),
          $sformatf("ch0 LOAD=%0d（期望 %0d）：0xFFFF_EC04 确实落到了通道 0",
                    soc.tp.u_ch0.load, LOAD0));

      chk("reg-load1",
          (soc.tp.u_ch1.load === LOAD1),
          $sformatf("ch1 LOAD=%0d（期望 %0d）：0xFFFF_EC14 确实落到了通道 1（addr[4] 选通道对）",
                    soc.tp.u_ch1.load, LOAD1));

      if (memw(EV0[15:0]) === 32'h000000AA)
        note = "mem[0x300]==0xAA：通道 0 的到期中断被 CPU 接住并进了 ISR0";
      else
        note = "mem[0x300]!=0xAA：通道 0 的中断没到 CPU（看 nb_irq_lines[0] / isr_addr[0]）";
      chk("ch0-isr", (memw(EV0[15:0]) === 32'h000000AA), note);

      if (memw(EV1[15:0]) === 32'h000000BB)
        note = "mem[0x304]==0xBB：通道 1 的到期中断被 CPU 接住并进了 ISR1";
      else
        note = "mem[0x304]!=0xBB：通道 1 的中断没到 CPU（看 nb_irq_lines[1] / isr_addr[1]）";
      chk("ch1-isr", (memw(EV1[15:0]) === 32'h000000BB), note);

      if (seen_irq0)
        note = "nb_irq_lines[0] 曾高：定时器通道 0 接到了机器的 irq0";
      else
        note = "nb_irq_lines[0] 从未高：定时器的 irq0 没接到中断线上";
      chk("irq0-line", seen_irq0, note);

      if (seen_irq1)
        note = "nb_irq_lines[1] 曾高：定时器通道 1 接到了机器的 irq1";
      else
        note = "nb_irq_lines[1] 从未高：定时器的 irq1 没接到中断线上";
      chk("irq1-line", seen_irq1, note);

      if (seen_onestop && seen_flag_clear)
        note = "阶段 1 期间观测到：单次到期后 EN 被硬件自动清零，且 ISR 的写 1 清让 flag 回到 0";
      else if (!seen_onestop)
        note = "从未观测到“定时器模式下 flag=1 且 EN=0” —— 单次自动停没生效？";
      else
        note = "单次自动停看到了，但 flag 一直没回到 0 —— ISR 的 W1C 没写进去？";
      chk("ch0-onestop", (seen_onestop && seen_flag_clear), note);

      if ((~timed_out) && (soc.cu.rf.u_ram.mem[15] === MARK))
        note = "r15==0x5A：两个通道的中断都进入、ISR 都 iret 回到主流程";
      else
        note = "r15!=0x5A：流程没跑完（中断没进 / iret 没回来 / 卡在 wait）";
      chk("done", (~timed_out) && (soc.cu.rf.u_ram.mem[15] === MARK), note);

      // ═══ 计数阶段（gpio[0] -> IDR -> 反相 -> 定时器）═══
      if (soc.tp.u_ch0.ctrl[3] === 1'b1)
        note = "通道 0 的 CTRL.SRC==1：确实切成了计数器模式（外部边沿当计数源）";
      else
        note = "通道 0 的 CTRL.SRC==0：没切成计数器模式（看程序那段 CTRL0=0x19 有没有写进去）";
      chk("cnt-src", (soc.tp.u_ch0.ctrl[3] === 1'b1), note);

      if (cnt_hold === CNT_HOLD)
        note = $sformatf("按住不放期间 COUNT=0x%08X（= %0d 个事件）：EDGE=1 数的是松开，按住不算",
                         cnt_hold, CNT_0 - cnt_hold);
      else
        note = $sformatf("按住期间 COUNT=0x%08X，期望 0x%08X —— 引脚一拉低就被计入了，说明数的其实是按下那一下（或者根本接错了信号源）",
                         cnt_hold, CNT_HOLD);
      chk("cnt-hold", (cnt_hold === CNT_HOLD), note);

      if (cnt_final === CNT_FINAL)
        note = $sformatf("松开那一刻 +1：COUNT=0x%08X（= %0d 个事件）—— 边沿落在“释放”上，与 ~idr 的下跳沿一致",
                         cnt_final, CNT_0 - cnt_final);
      else
        note = $sformatf("松开后 COUNT=0x%08X，期望 0x%08X：边沿极性不对（检查 CTRL.EDGE 与那一次反相）",
                         cnt_final, CNT_FINAL);
      chk("cnt-final", (cnt_final === CNT_FINAL), note);

      cnt_prog = memw(EVCNT[15:0]);
      if (cnt_prog === cnt_final)
        note = $sformatf("程序自己读回 0x%08X，与 tb 观测一致：CPU 经 MMIO 读 COUNT 这条路也通", cnt_prog);
      else
        note = $sformatf("程序读回 0x%08X != tb 观测 0x%08X（读 COUNT 的 MMIO 通路不对？）",
                         cnt_prog, cnt_final);
      chk("cnt-prog", (cnt_prog === cnt_final), note);

      $display("TIMER_CPU SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("TIMER_CPU RESULT: PASS");
      else
        $display("TIMER_CPU RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
