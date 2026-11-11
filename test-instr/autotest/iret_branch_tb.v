//=============================================================================
// iret_branch_tb.v -- 【iret 返回地址：分支生效后立即被中断】（配合 iret_branch.asm）
//
// 这条测试专门盯 cpu_2bus_ver.v 的 iret_addr 采样时机：
//
//     always@(posedge clk)
//       else if (ce) if(!interrupt_pending && !isr_running)
//         iret_addr <= pc_pointing;      // 连续影子
//
//   iret_addr 与 pcptr 的 data 在同一个 posedge 更新，两者都取旧值 ——
//   所以 iret_addr 恒定**滞后 PC 一拍**。顺序执行时 PC 稳定好几个周期，
//   看不出来；但"跳转生效的那一拍"PC 变了，若中断恰好在紧随其后的指令
//   边界被接受，iret_addr 里留下的就是**跳转前的 fall-through 地址**。
//
// 为什么中断必然落在那个窗口（确定性，不需要调时序）：
//   程序在 0x200 上是 `beq r0,r0,@self`（跳到自身的无限自循环）。
//   自循环体只有这一条指令，而分支的 PC 写入微指令就是该指令的最后一条 ——
//   mpc 紧接着回到 0。所以循环里**每一个**指令边界的前一拍都是"PC 刚被改写"。
//   tb 只要在 CPU 进入循环后把 exti[0] 拉高，中断就必然踩中窗口。
//
// 判据：
//   check1 isr-entered   pc 到达过 0x300：中断确实进来了（否则测试无意义）
//   check2 iret-addr     ISR 期间 iret_addr == 0x200（bug 时为 0x204）
//   check3 no-fallthru   mem[0x3F8] != 0x0BAD：0x204 的 sw 没被执行
//   check4 isr-cleared   iret 之后 isr_running 回到 0：中断通路仍可用
//
// 说明：check 的 note 一律用 ASCII。`$display("%0s", <宽 reg>)` 打印多字节
//   UTF-8 汉字会被截断成乱码（本仓库其它 tb 也有这个问题），这里不跟。
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "IRET_BR SUMMARY: <pass>/4 PASS, <fail> FAIL"
//   结论: "IRET_BR RESULT: PASS" / "IRET_BR RESULT: FAIL (...)"
//   run_iret_branch.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module iret_branch_tb;

   localparam integer N       = 4;
   localparam integer MAXC    = 4000;
   localparam [31:0]  SELF_PC = 32'h00000200;   // beq r0,r0,@self 的地址
   localparam [31:0]  ISR_PC  = 32'h00000300;   // 配置给 irq2(exti[0]=INT0) 的入口
   localparam [15:0]  EVID_A  = 16'h03F8;       // fall-through 证据字
   localparam [31:0]  DEAD    = 32'h00000BAD;   // fall-through 才会写的值

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   // exti 由 tb 驱动；经 irq_map.v 直连中断线（exti[0]=INT0=irq2）
   reg [4:0] exti = 5'b00000;

   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(exti));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, cyc, npass, nfail, timed_out;
   integer         evid;

   reg             armed        = 0;   // CPU 已进入 0x200 自循环
   reg             isr_seen     = 0;   // 中断被接受过
   reg             isr_active   = 0;   // soc.cu.isr_running 打一拍（见下）
   reg             iret_captured= 0;
   reg [31:0]      iret_seen    = 32'h0;
   reg             isr_cleared  = 0;   // isr_running 回到 0 过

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

   task chk;
      input [8*16-1:0] nm;
      input            ok;
      input [8*80-1:0] note;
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

   // ---- 中断注入 + 观测 ----
   // 见到 CPU 进入 0x200 自循环后拉高 exti[0]（一直保持）；ISR 期间抓 iret_addr。
   //
   // ⚠ 抓 iret_addr 比 isr_running 上升**晚一拍**（用 isr_active 触发）。
   //   isr_active 是个纯保险：2026-10-05 之后 cpu_2bus_ver.v 的 isr_running
   //   已经改成**非阻塞**赋值了，同沿去读不会再撞上 active 区的顺序问题；
   //   而且 iret_addr 的寄存器本体也搬到了 intr_ctrl（见文件头）。
   //   但这条 tb 正是用来守"捕获时机"的，晚一拍读到的还是同一个冻结值，
   //   留一层缓冲不亏。
   always @(posedge clk) begin
      if (soc.cu.pc_pointing === SELF_PC) armed <= 1'b1;
      if (armed) exti[0] <= 1'b1;

      if (soc.cu.pc_pointing === ISR_PC) isr_seen <= 1'b1;
      if (soc.cu.isr_running)            isr_seen <= 1'b1;

      isr_active <= soc.cu.isr_running;

      if (isr_active && !iret_captured) begin
         iret_seen     <= soc.ic.iret_addr;   // 冻结中，晚一拍读同样有效
         iret_captured <= 1'b1;
      end
      if (!soc.cu.isr_running && isr_seen)
         isr_cleared <= 1'b1;
   end

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "iret_branch.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         iret_branch_tb.clk, iret_branch_tb.rst, iret_branch_tb.exti,
         iret_branch_tb.soc.cu.pc_pointing,
         iret_branch_tb.soc.cu.past_pc,
         iret_branch_tb.soc.cu.mc_mpc,
         iret_branch_tb.soc.cu.mc_opcode,
         iret_branch_tb.soc.cu.mc_ctrl_signal,
         iret_branch_tb.soc.cu.interrupt_pending,
         iret_branch_tb.soc.cu.isr_running,
         iret_branch_tb.soc.ic.iret_addr,
         iret_branch_tb.soc.cu.isr_entry,
         iret_branch_tb.soc.nb_irq_lines,
         iret_branch_tb.soc.ic.irqs,
         iret_branch_tb.soc.ic.isr_en,
         iret_branch_tb.soc.ic.isr_global_en);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "iret_branch.hex";
      #1;
      // block0 只有 16K = 4096 字（doc/dma-design.md §3）
      for (i = 0; i < 4096; i = i + 1)
        soc.mem.ram.mem[i] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0; nfail = 0; cyc = 0; evid = 0;

      $display("=== iret 返回地址：分支生效后立即被中断 ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      while (!isr_seen && cyc < MAXC) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = !isr_seen;

      // 等 ISR 跑完（iret 退出）
      while (soc.cu.isr_running && cyc < MAXC) begin
         @(posedge clk);
         cyc = cyc + 1;
      end

      // 给 fall-through 侧足够时间把证据字写出来
      repeat (200) @(posedge clk);

      evid = memw(EVID_A);

      $display("    isr_seen=%b  isr_cleared=%b  cyc~%0d", isr_seen, isr_cleared, cyc);
      $display("    iret_addr=0x%08X  (expect 0x%08X; bug -> 0x%08X)",
               iret_seen, SELF_PC, SELF_PC + 4);
      $display("    mem[0x3F8]=0x%08X  (expect 0; == 0x%08X means fall-through ran)",
               evid, DEAD);
      $display("    irq: exti=%b irq_lines=%b ic.irqs=%b isr_en=%b global_en=%b",
               exti, soc.nb_irq_lines, soc.ic.irqs, soc.ic.isr_en, soc.ic.isr_global_en);

      chk("isr-entered",
          isr_seen,
          isr_seen ? "pc reached 0x300: interrupt was really taken, test is valid"
                   : "pc never reached 0x300: no interrupt (check exti / isr_global_en)");

      chk("iret-addr",
          (iret_seen === SELF_PC),
          (iret_seen === SELF_PC)
             ? "iret_addr == 0x200: captured the PC after the branch took effect"
             : "iret_addr != 0x200: captured one cycle stale (branch fall-through)");

      chk("no-fallthru",
          (evid !== DEAD),
          (evid !== DEAD)
             ? "mem[0x3F8] untouched: iret did not return to the branch fall-through"
             : "mem[0x3F8] == evidence: iret returned to 0x204, branch target lost");

      chk("isr-cleared",
          isr_cleared,
          isr_cleared ? "isr_running back to 0 after iret: interrupt path still usable"
                      : "isr_running never cleared: iret did not exit normally");

      $display("IRET_BR SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("IRET_BR RESULT: PASS");
      else if (timed_out)
        $display("IRET_BR RESULT: FAIL (%0d/%0d 项不符, 且中断未进入)", nfail, N);
      else
        $display("IRET_BR RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
