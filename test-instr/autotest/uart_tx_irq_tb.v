//=============================================================================
// uart_tx_irq_tb.v -- irq4（UART 发送完成）的最小 SoC 级验证（配合 uart_tx_irq.asm）
//
//   为什么需要这支 tb
//   ----------------
//   uart_dev_tb 只验到"STAT[5] 的语义"；而"tx_empty -> 1 拍脉冲 -> exti[4]
//   线与 -> nb_irq_lines[4] -> intr_ctrl 挂起 -> CPU 进 ISR -> iret"这条链横跨
//   uart_dev / soc_v2 / intr_ctrl / CPU 四个模块，组件测试碰不到。这里用
//   **一个存储器预装的程序 + 整颗 SoC**，把这条链端到端跑一遍。
//
//   判据（8 项）：
//     1. isr_addr[4] 配成了 0x100            —— MMIO 写到了正确的向量槽
//     2. nb_irq_lines[4] 上**恰好 1 个** 1 拍脉冲 —— 事件进了中断线且不重复
//     3. ic.irqs[4] 被置起过                 —— intr_ctrl 采到了
//     4. pc 到过 0x100                       —— isr_entry 路由正确
//     5. **只进过 1 次 ISR**                 —— 送的是脉冲不是电平（电平会风暴）
//     6. ISR 证据字 0x3F4 == 0xA5            —— ISR 真的执行了
//     7. 主程序证据字 0x3F0 == 0x5A5A        —— 主程序看到过 STAT[5]=1
//     8. 结束时 ic.irqs[4] == 0              —— ISR 的 W1C 生效且没有重新触发
//
//   用法：bash test-instr/autotest/run_uart_irq.sh（汇编 + 编译 + 根目录运行），
//         别单独跑 vvp（微码是相对仓库根的 ./data/*.hex）。
//
//   输出：每条 "  PASS/FAIL  <name>  <说明>"，最后
//         "UART_IRQ SUMMARY: <n>/8 PASS, <m> FAIL" + "UART_IRQ RESULT: ..."
//=============================================================================
`timescale 1ns/1ps

module uart_tx_irq_tb;

   localparam integer MAXC      = 20000;   // 主流程超时（拍）
   localparam [15:0]  MAIN_FLAG = 16'h03F0;
   localparam [15:0]  ISR_FLAG  = 16'h03F4;
   localparam [31:0]  MAIN_VAL  = 32'h00005A5A;
   localparam [31:0]  ISR_VAL   = 32'h000000A5;
   localparam [31:0]  ISR_PC    = 32'h00000100;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   // 本测试不用 exti（irq4 的脉冲来自 uart_dev），adc 固定 0；
   // uart1_rx 空闲接高，别让 rx 悬空把 FIFO 灌成 x。
   myrisc32_soc soc
     (
      .clk(clk), .rst(rst),
      .uart1_rx(1'b1),
      .exti(5'b0),
      .dbg_rx(1'b1)
      );

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;

   integer i, k, cyc;
   integer npass, nfail;
   integer n_irq4_cyc;        // nb_irq_lines[4] 为高的 negedge 数（脉冲 = 1 个数）
   integer n_pending;         // ic.irqs[4] 为高的 negedge 数（被采到过就 >0）
   integer n_entry;           // 进 ISR 的次数（pc_pointing == 0x100 的上升沿）
   reg     seen_isr;
   reg     prev_pc100;
   reg     timed_out;

   // 宽 RAM 是字数组，这里按字节读（小端）——与 intr_cpu_tb 同一套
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

   // ---- 观测：全部在 negedge 采（irq4 的脉冲只宽 1 拍，posedge 采会漏）----
   always @(negedge clk) begin
      if (soc.nb_irq_lines[4]) n_irq4_cyc = n_irq4_cyc + 1;
      if (soc.ic.irqs[4])      n_pending  = n_pending + 1;
      if (soc.cu.pc_pointing === ISR_PC) begin
         seen_isr = 1'b1;
         if (!prev_pc100) n_entry = n_entry + 1;
         prev_pc100 = 1'b1;
      end else
         prev_pc100 = 1'b0;
   end

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-14s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-14s %0s", nm, note); end
      end
   endtask

   // ---- 预装程序 ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "uart_tx_irq_words.hex";
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "uart_tx_irq.vcd";
      #1;
      for (k = 0; k < 4096; k = k + 1)   // block0 = 16K = 4096 字
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 波形（只留关键信号；别把 64KB SRAM/微码 BRAM 导进来）----
   initial begin
      $dumpfile(vcdpath);
      $dumpvars(0,
         uart_tx_irq_tb.clk, uart_tx_irq_tb.rst,
         uart_tx_irq_tb.soc.uc1.tx_empty,
         uart_tx_irq_tb.soc.uc1.tx_busy,
         uart_tx_irq_tb.soc.uc1.tx_fifo_empty,
         uart_tx_irq_tb.soc.nb_irq_lines,
         uart_tx_irq_tb.soc.ic.irqs,
         uart_tx_irq_tb.soc.ic.isr_en,
         uart_tx_irq_tb.soc.ic.isr_global_en,
         uart_tx_irq_tb.soc.cu.interrupt_pending,
         uart_tx_irq_tb.soc.cu.isr_running,
         uart_tx_irq_tb.soc.cu.pc_pointing);
   end

   // ---- 主流程 ----
   initial begin
      npass = 0; nfail = 0; cyc = 0;
      n_irq4_cyc = 0; n_pending = 0; n_entry = 0;
      seen_isr = 1'b0; prev_pc100 = 1'b0; timed_out = 1'b0;

      $display("=== uart_tx_irq: irq4（UART 发送完成）端到端 ===");
      $display("    镜像 %0s", hexpath);
      wait (rst == 0);

      // 等主程序写完证据字（它先等 tx_empty，再写 0x3F0）
      while ((memw(MAIN_FLAG) !== MAIN_VAL) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (memw(MAIN_FLAG) !== MAIN_VAL);

      // 再放一段，让 ISR 有机会跑完（正常情况下中断在主程序自旋前就到了）
      repeat (500) @(posedge clk);

      if (timed_out)
        $display("    !! %0d 拍内主程序没写 0x3F0=0x5A5A —— 仍做全量判定", MAXC);
      else
        $display("    主程序证据字出现在第 %0d 拍", cyc);

      $display("    状态: isr_addr[4]=0x%08X irq4 高电平拍数=%0d 挂起拍数=%0d ISR 次数=%0d",
               soc.ic.isr_addr[4], n_irq4_cyc, n_pending, n_entry);
      $display("          iret_addr=0x%08X isr_running=%b irqs=%b irq_lines=%b",
               soc.ic.iret_addr, soc.cu.isr_running,
               soc.ic.irqs, soc.nb_irq_lines);
      $display("          证据字: 0x3F0=0x%08X 0x3F4=0x%08X",
               memw(MAIN_FLAG), memw(ISR_FLAG));

      chk("isr-vector", soc.ic.isr_addr[4] === ISR_PC,
          "isr_addr[4] = 0x100（向量槽 0xFFFF_F030 写对了）");
      chk("event-irq4", n_irq4_cyc == 1,
          $sformatf("nb_irq_lines[4] 上恰好 1 个 1 拍脉冲（实测 %0d 拍高电平）",
                    n_irq4_cyc));
      chk("irq-latched", n_pending >= 1,
          "ic.irqs[4] 被置起过（intr_ctrl 采到了这 1 拍）");
      chk("isr-entry", seen_isr,
          "pc 到达过 0x100（isr_entry 路由正确）");
      chk("isr-once", n_entry == 1,
          $sformatf("只进过 %0d 次 ISR（脉冲而不是电平，所以没有中断风暴）", n_entry));
      chk("isr-ran", memw(ISR_FLAG) === ISR_VAL,
          "0x3F4 == 0xA5：ISR 执行过");
      chk("tx-empty", memw(MAIN_FLAG) === MAIN_VAL,
          "0x3F0 == 0x5A5A：主程序看到过 STAT[5]=1");
      chk("irq-cleared", soc.ic.irqs[4] === 1'b0,
          "结束时 irqs[4]=0（W1C 清掉且没有被重新触发）");

      if (nfail == 0)
        $display("\nUART_IRQ SUMMARY: %0d/8 PASS, 0 FAIL\nUART_IRQ RESULT: PASS", npass);
      else
        $display("\nUART_IRQ SUMMARY: %0d/8 PASS, %0d FAIL\nUART_IRQ RESULT: FAIL",
                 npass, nfail);
      $finish;
   end

   // 兜底超时
   initial begin
      #2000000;
      $display("!! uart_tx_irq_tb 兜底超时");
      $display("\nUART_IRQ RESULT: FAIL (hard timeout)");
      $finish;
   end

endmodule
