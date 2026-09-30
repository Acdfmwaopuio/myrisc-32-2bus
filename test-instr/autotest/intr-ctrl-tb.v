//=============================================================================
// intr-ctrl-tb.v -- 中断控制器 intr_ctrl 单元测试（不跑 CPU，直接打总线口）
//
// 为什么单独测：intr_ctrl 的职责是"把 irq_lines 变成 intr/intr_id/isr_entry"，
//   和 CPU 微码那一堆东西无关。直接驱动它的 req_* 握手口，可以把
//   「电平/边沿触发」「使能门控」「优先级编码」「向量表」「软件触发/清除」
//   一条条钉死，不受取指时序干扰。
//
// 握手时序（从 intr_ctrl.v 读出来的，必须照它来）：
//   * 数据更新逻辑 (:104) 是 `always@(posedge ~clk)` 且只在 `status==st_ready`
//     那一档干活 —— 也就是 req_* 必须在 posedge clk 之后变化，等紧接的那个
//     negedge 才被采样。
//   * status (:95) 在 posedge clk 更新：st_ready→st_done 只要 req_valid。
//   所以一次事务是 3 拍：posedge 拉 req_valid → negedge 数据落地
//   → posedge 见 req_done 并撤 req_valid → posedge status 回 st_ready。
//   下面的 bus_wr / bus_rd 就是这个节奏；如果直接按"组合握手"的直觉去驱动，
//   数据逻辑会在 st_done 档空转，一个寄存器都写不进去。
//
// 判据里有两处是**按挂起标志(flag)语义**下的期望，不是按现状描述：
//   * edge-latch  : 上跳沿触发的中断，应该在"被清除前"一直挂着；
//                   否则线一保持在 1 就再没有上跳沿，中断整个丢掉。
//   * swtrig-latch: 软件触发(写 0x10)应置起标志并保持到写 0x0c 清除；
//                   这正是 0x0c「写 1 清除」和 0x0c「读回 irqs」存在的理由。
//   这两项会直接把**实测脉冲拍数**打出来，方便判读是不是"一锤子买卖"。
//
// 用法（不依赖微码/汇编，任何目录都能跑）：
//   iverilog -g2012 -s intr_ctrl_tb -o /tmp/intr_ctrl_tb.vvp \
//            rtl-design/intr_ctrl.v tbs/intr-ctrl-tb.v
//   vvp /tmp/intr_ctrl_tb.vvp +vcd=/tmp/intr_ctrl.vcd
// 或直接 `make intr_ctrl_tb`（退出码 0 = 全过）。
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "INTRCTRL SUMMARY: <pass>/17 PASS, <fail> FAIL"
//   结论: "INTRCTRL RESULT: PASS" / "INTRCTRL RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module intr_ctrl_tb;

   localparam integer NCHK = 17;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   reg         req_valid = 0;
   reg         req_write = 0;
   reg  [31:0] req_addr  = 0;
   reg  [31:0] req_wdata = 0;
   wire [31:0] req_rdata;
   wire        req_ready, req_done;
   wire [1:0]  status;
   reg  [7:0]  irq_lines = 0;

   wire        intr;
   wire [3:0]  intr_id;
   wire [31:0] isr_entry;

   intr_ctrl dut(.clk(clk), .rst(rst),
                 .req_valid(req_valid), .req_ready(req_ready), .req_done(req_done),
                 .req_write(req_write), .req_addr(req_addr), .req_wdata(req_wdata),
                 .req_rdata(req_rdata), .status(status),
                 .irq_lines(irq_lines),
                 .intr(intr), .intr_id(intr_id), .isr_entry(isr_entry));

   reg [8*256-1:0] vcdpath;
   integer         npass = 0, nfail = 0;
   reg [31:0]      rd;
   integer         edge_ticks, sw_ticks;
   reg [31:0]      sw_irqs;
   reg             sw_irq_peak, edge_irq_peak;

   // 监视：真正到达 DUT 的"写 0x10"事务条数（证明写没写进去，与 irqs 是否被
   //   另一个 always 块压掉无关）
   integer         mon_wr10 = 0;
   always @(posedge ~clk)
     if ((rst === 1'b0) && (status === 2'd0) && (req_valid === 1'b1) &&
         (req_write === 1'b1) && (req_addr === 32'h10))
       mon_wr10 = mon_wr10 + 1;

   // ---- 一次总线写：posedge 拉 valid，下一个 negedge 落地，再 posedge 收尾 ----
   task bus_wr;
      input [31:0] a;
      input [31:0] d;
      begin
         @(posedge clk);
         req_valid <= 1'b1; req_write <= 1'b1; req_addr <= a; req_wdata <= d;
         @(posedge clk);                 // 前一个 negedge 已写进去
         req_valid <= 1'b0;
         @(posedge clk);                 // status 回 st_ready
         #1;
      end
   endtask

   // ---- 一次总线读 ----
   task bus_rd;
      input  [31:0] a;
      output [31:0] d;
      begin
         @(posedge clk);
         req_valid <= 1'b1; req_write <= 1'b0; req_addr <= a;
         @(posedge clk);                 // req_rdata 已在前一个 negedge 锁存
         d = req_rdata;
         req_valid <= 1'b0;
         @(posedge clk);
         #1;
      end
   endtask

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-14s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-14s %0s", nm, note);
         end
      end
   endtask

   // ---- 看门狗：卡住就别让 vvp 挂死 ----
   initial begin
      #400000;
      $display("INTRCTRL SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail + 1);
      $display("INTRCTRL RESULT: FAIL (timeout / 卡死)");
      $finish;
   end

   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "intr_ctrl.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0, intr_ctrl_tb);
   end

   initial begin : main
      reg [31:0] r00, r04, r08, r20, r3c, r2c;
      reg [31:0] ri, re, lvl_irqs;
      reg        lvl_before;
      integer    i;

      $display("=== intr_ctrl: 中断控制器单元测试 ===");

      // ── 复位 ──
      rst = 1; irq_lines = 8'h00;
      repeat (4) @(posedge clk);
      rst = 0;
      repeat (2) @(posedge clk);

      // ── 1) 复位默认值 ──
      bus_rd(32'h00, r00);
      bus_rd(32'h04, r04);
      bus_rd(32'h08, r08);
      bus_rd(32'h0c, rd);
      chk("reset-defaults",
          (r00 === 32'h0) && (r04 === 32'h0) && (r08 === 32'h0) && (rd === 32'h0) &&
          (intr === 1'b0) && (intr_id === 4'hF) && (isr_entry === 32'h0) &&
          (req_ready === 1'b1) && (req_done === 1'b0),
          $sformatf("0x00=0x%08X 0x04=0x%08X 0x08=0x%08X 0x0c=0x%08X intr=%b id=0x%X entry=0x%08X ready=%b done=%b",
                    r00, r04, r08, rd, intr, intr_id, isr_entry, req_ready, req_done));

      // ── 2) 寄存器回环（向量表 + isr_en + 触发类型）──
      bus_wr(32'h20, 32'h00000100);      // isr_addr[0]
      bus_wr(32'h2c, 32'h00000400);      // isr_addr[3]
      bus_wr(32'h04, 32'h000000A5);      // isr_en
      bus_wr(32'h08, 32'h00000002);      // isr_trig_type
      bus_rd(32'h04, rd); r04 = rd;
      bus_rd(32'h08, rd); r08 = rd;
      bus_rd(32'h20, rd); r20 = rd;
      bus_rd(32'h2c, rd); r2c = rd;
      chk("reg-rw",
          (r04 === 32'hA5) && (r08 === 32'h02) && (r20 === 32'h100) && (r2c === 32'h400),
          $sformatf("0x04=0x%08X(期望A5) 0x08=0x%08X(期望2) 0x20=0x%08X(期望100) 0x2C=0x%08X(期望400)",
                    r04, r08, r20, r2c));

      // ── 3) 向量表地址必须 4 字节对齐 ──
      bus_wr(32'h22, 32'hDEADBEEF);      // 非对齐：不该写进去
      bus_rd(32'h20, rd); r20 = rd;
      chk("vec-align",
          (r20 === 32'h100),
          $sformatf("写 0x22 后 isr_addr[0]=0x%08X（期望仍是 0x00000100 —— 0x22 未对齐应被忽略）", r20));

      // ── 4) 向量表最后一格 0x3C（index 7）应可写 ──
      bus_wr(32'h3c, 32'h00000077);
      bus_rd(32'h3c, rd); r3c = rd;
      chk("vec-edge",
          (r3c === 32'h77),
          $sformatf("isr_addr[7](0x3C)=0x%08X（期望 0x00000077）", r3c));

      // ── 5) 全局使能门控：global=0，线高也不该有 intr ──
      bus_wr(32'h00, 32'h0);
      bus_wr(32'h04, 32'h01);
      bus_wr(32'h08, 32'h0);            // 电平触发
      irq_lines = 8'h01;
      repeat (5) @(posedge clk);
      chk("gate-global",
          (intr === 1'b0),
          $sformatf("isr_global_en=0 + irq_lines[0]=1 → intr=%b（期望 0）", intr));

      // ── 6) 单独使能掩码：global=1、isr_en=0，线高也不该有 intr ──
      bus_wr(32'h00, 32'h1);
      bus_wr(32'h04, 32'h0);
      irq_lines = 8'hFF;
      repeat (5) @(posedge clk);
      chk("gate-mask",
          (intr === 1'b0),
          $sformatf("isr_en=0 + irq_lines=FF → intr=%b（期望 0）", intr));

      // ── 7) 电平触发：线高 → intr/intr_id/isr_entry 全对 ──
      bus_wr(32'h04, 32'h01);
      irq_lines = 8'h01;
      repeat (5) @(posedge clk);
      chk("level-live",
          (intr === 1'b1) && (intr_id === 4'h0) && (isr_entry === 32'h100),
          $sformatf("irq_lines[0]=1 → intr=%b id=0x%X entry=0x%08X（期望 1 / 0x0 / 0x00000100）",
                    intr, intr_id, isr_entry));

      // ── 8) 只读寄存器 0x10=中断号、0x14=中断入口 ──
      bus_rd(32'h10, rd); ri = rd;
      bus_rd(32'h14, rd); re = rd;
      chk("id-entry-read",
          (ri === 32'h0) && (re === 32'h100),
          $sformatf("读 0x10=0x%08X(期望0) 0x14=0x%08X(期望0x100)", ri, re));

      // ── 9) 电平触发必须"可重复采样"：线保持高，intr 一直高 ──
      repeat (20) @(posedge clk);
      chk("level-hold",
          (intr === 1'b1),
          $sformatf("线保持高 20 拍后 intr=%b（期望 1 —— 电平触发靠每拍重新置位保持）", intr));

      // ── 10) 0x0c 读回 irqs（电平源应能读出来）──
      bus_rd(32'h0c, rd); lvl_irqs = rd;
      chk("irqs-read",
          (lvl_irqs[0] === 1'b1),
          $sformatf("电平触发中读 0x0c = 0x%08X（期望 bit0=1）", lvl_irqs));

      // ── 11) 线拉低 → intr 落 ──
      irq_lines = 8'h00;
      repeat (5) @(posedge clk);
      chk("level-drop",
          (intr === 1'b0),
          $sformatf("irq_lines=0 → intr=%b（期望 0）", intr));

      // ── 12/13/14) 优先级编码 ──
      repeat (3) @(posedge clk);
      bus_wr(32'h04, 32'h24);           // 使能 irq2 与 irq5
      bus_wr(32'h28, 32'h00000C00);     // isr_addr[2] = 0xC00
      bus_wr(32'h34, 32'h00000F00);     // isr_addr[5] = 0xF00
      irq_lines = 8'h24;                // 2 和 5 同时来
      repeat (5) @(posedge clk);
      chk("prio-lo",
          (intr === 1'b1) && (intr_id === 4'h2) && (isr_entry === 32'hC00),
          $sformatf("irq2+irq5 同高 → id=0x%X entry=0x%08X（期望 0x2 / 0x00000C00，取小号）",
                    intr_id, isr_entry));

      irq_lines = 8'h20;                // 只剩 5
      repeat (5) @(posedge clk);
      chk("prio-hi",
          (intr === 1'b1) && (intr_id === 4'h5) && (isr_entry === 32'hF00),
          $sformatf("只有 irq5 → id=0x%X entry=0x%08X（期望 0x5 / 0x00000F00）",
                    intr_id, isr_entry));

      irq_lines = 8'h00;
      repeat (5) @(posedge clk);
      chk("prio-none",
          (intr === 1'b0) && (intr_id === 4'hF),
          $sformatf("无线高 → intr=%b id=0x%X（期望 0 / 0xF）", intr, intr_id));

      // ── 15) 上跳沿触发：给一个上升沿后把线保持住，数 intr 高了几拍 ──
      bus_wr(32'h04, 32'h02);           // 只使能 irq1
      bus_wr(32'h08, 32'h02);           // irq1 改成上跳沿
      irq_lines = 8'h00;
      repeat (3) @(posedge clk);
      edge_ticks = 0;
      edge_irq_peak = 1'b0;
      irq_lines = 8'h02;                // ↑ 上升沿
      for (i = 0; i < 12; i = i + 1) begin
         @(posedge clk);
         if (intr === 1'b1) edge_ticks = edge_ticks + 1;
         if (dut.irqs[1] === 1'b1) edge_irq_peak = 1'b1;
      end
      chk("edge-latch",
          (intr === 1'b1),
          $sformatf("上升沿后 12 拍里 intr 高 %0d 拍、12 拍后 intr=%b（期望一直挂着直到清除：0x0c 或应答）",
                    edge_ticks, intr));
      irq_lines = 8'h00;
      repeat (3) @(posedge clk);
      // 挂起标志语义下，边沿请求必须由软件(或应答)清掉才不会污染后面的用例；
      // 这一步本身就是"边沿标志需要清除"的必要动作，两种实现下都无害。
      bus_wr(32'h0c, 32'h02);           // 清 irq1 的挂起位
      repeat (3) @(posedge clk);

      // ── 16) 软件触发（写 0x10）：应置起挂起标志并保持 ──
      bus_wr(32'h08, 32'h00);           // 回到电平触发（软件触发本来与线无关）
      bus_wr(32'h04, 32'h01);           // 使能 irq0
      irq_lines = 8'h00;
      repeat (3) @(posedge clk);
      @(posedge clk);
      req_valid <= 1'b1; req_write <= 1'b1; req_addr <= 32'h10; req_wdata <= 32'h1;
      @(posedge clk);                   // 前一个 negedge 已置 irqs[0]
      req_valid <= 1'b0;
      sw_ticks = 0;
      sw_irq_peak = 1'b0;
      for (i = 0; i < 12; i = i + 1) begin
         if (intr === 1'b1) sw_ticks = sw_ticks + 1;
         if (dut.irqs[0] === 1'b1) sw_irq_peak = 1'b1;
         @(posedge clk);
      end
      bus_rd(32'h0c, rd); sw_irqs = rd;
      chk("swtrig-latch",
          (sw_ticks >= 12) && (sw_irqs[0] === 1'b1),
          $sformatf("写 0x10 触发后 12 拍里 intr 高 %0d 拍、irqs[0] 出现过高=%b、0x0c 读回 0x%08X（期望一直挂着、bit0=1）",
                    sw_ticks, sw_irq_peak, sw_irqs));

      // ── 17) 软件清除（写 0x0c）：把挂起标志清掉 ──
      lvl_before = intr;
      bus_wr(32'h0c, 32'h01);
      repeat (3) @(posedge clk);
      chk("swtrig-clear",
          (lvl_before === 1'b1) && (intr === 1'b0),
          $sformatf("写 0x0c 前 intr=%b、写后 intr=%b（期望 1 → 0）", lvl_before, intr));

      $display("    (实测: 边沿触发 12 拍窗口内 intr 高 %0d 拍 (irqs[1] 出现过高=%b); 软件触发 intr 高 %0d 拍 (irqs[0] 出现过高=%b); 到达 DUT 的写 0x10 事务 %0d 条)",
               edge_ticks, edge_irq_peak, sw_ticks, sw_irq_peak, mon_wr10);
      $display("INTRCTRL SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail);
      if (nfail == 0)
        $display("INTRCTRL RESULT: PASS");
      else
        $display("INTRCTRL RESULT: FAIL (%0d/%0d 项不符)", nfail, NCHK);
      $finish;
   end

endmodule
