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
// 判据（8 项）
//   1 reg-load0   ch0 LOAD 读回 40？不 —— 读回 20：说明 0xFFFF_EC04 落到了 ch0
//   2 reg-load1   ch1 LOAD 读回 120：说明 0xFFFF_EC14 落到了 ch1（通道选择位对）
//   3 ch0-isr     mem[0x300] == 0xAA：通道 0 的中断进到了 CPU
//   4 ch1-isr     mem[0x304] == 0xBB：通道 1 的中断进到了 CPU
//   5 irq0-line   nb_irq_lines[0] 曾经拉高过（定时器 -> 机器的 irq0）
//   6 irq1-line   nb_irq_lines[1] 曾经拉高过（定时器 -> 机器的 irq1）
//   7 ch0-onestop 单次到期后 EN 自动清零、且 ISR 的 W1C 生效（flag=0）
//   8 done        r15 == 0x5A：两个中断都进入并 iret 成功
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "TIMER_CPU SUMMARY: <pass>/8 PASS, <fail> FAIL"
//   结论: "TIMER_CPU RESULT: PASS" / "TIMER_CPU RESULT: FAIL (...)"
//   run_timer_cpu.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module timer_cpu_tb;

   localparam integer N        = 8;
   localparam [31:0]  MARK     = 32'h0000005A;   // timer_cpu.asm 末尾的 marker (r15)
   localparam [31:0]  EV0      = 32'h00000300;   // ISR0 证据字
   localparam [31:0]  EV1      = 32'h00000304;   // ISR1 证据字
   localparam [31:0]  LOAD0     = 32'd20;
   localparam [31:0]  LOAD1     = 32'd120;
   localparam integer MAXC     = 40000;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   // exti **故意恒 0**：本 tb 里唯一的中断源必须是定时器
   reg [4:0] exti = 5'b00000;

   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(exti));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc;
   integer         npass, nfail;
   integer         timed_out;
   reg             seen_irq0 = 0, seen_irq1 = 0, seen_tick0 = 0;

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

   // ---- 观察：中断线真的被定时器拉高过吗；tick 有没有活 ----
   always @(posedge clk) begin
      if (soc.nb_irq_lines[0] === 1'b1) seen_irq0 <= 1'b1;
      if (soc.nb_irq_lines[1] === 1'b1) seen_irq1 <= 1'b1;
      if (soc.timer_tick0      === 1'b1) seen_tick0 <= 1'b1;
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
         timer_cpu_tb.soc.tp.u_ch1.flag);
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

      while ((soc.cu.rf.regs[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (soc.cu.rf.regs[15] !== MARK);

      if (timed_out)
        $display("  !! 未在 %0d 拍内出现 marker 0x5A（中断没进来 / 没返回）", MAXC);
      else
        $display("    marker (r15=0x%02X) 出现在第 %0d 拍", soc.cu.rf.regs[15], cyc);

      $display("    通道 0: CTRL=0x%02X LOAD=%0d COUNT=%0d flag=%b",
               soc.tp.u_ch0.ctrl, soc.tp.u_ch0.load,
               soc.tp.u_ch0.count, soc.tp.u_ch0.flag);
      $display("    通道 1: CTRL=0x%02X LOAD=%0d COUNT=%0d flag=%b",
               soc.tp.u_ch1.ctrl, soc.tp.u_ch1.load,
               soc.tp.u_ch1.count, soc.tp.u_ch1.flag);
      $display("    中断线: irq0见过=%b irq1见过=%b | ic.irqs=%b isr_en=%b",
               seen_irq0, seen_irq1, soc.ic.irqs, soc.ic.isr_en);
      $display("    证据字: mem[0x300]=0x%08X mem[0x304]=0x%08X | tick0见过=%b",
               memw(EV0[15:0]), memw(EV1[15:0]), seen_tick0);
      $display("    寄存器: r13=%08X r14=%08X r15=%08X",
               soc.cu.rf.regs[13], soc.cu.rf.regs[14], soc.cu.rf.regs[15]);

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

      chk("ch0-onestop",
          (soc.tp.u_ch0.ctrl[0] === 1'b0) && (soc.tp.u_ch0.flag === 1'b0),
          $sformatf("单次到期后 EN 自动清零(%b)、ISR 的 W1C 生效 flag=%b（都期望 0）",
                    soc.tp.u_ch0.ctrl[0], soc.tp.u_ch0.flag));

      if ((~timed_out) && (soc.cu.rf.regs[15] === MARK))
        note = "r15==0x5A：两个通道的中断都进入、ISR 都 iret 回到主流程";
      else
        note = "r15!=0x5A：流程没跑完（中断没进 / iret 没回来 / 卡在 wait）";
      chk("done", (~timed_out) && (soc.cu.rf.regs[15] === MARK), note);

      $display("TIMER_CPU SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("TIMER_CPU RESULT: PASS");
      else
        $display("TIMER_CPU RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
