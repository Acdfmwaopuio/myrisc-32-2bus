//=============================================================================
// intr_ctrl_tb.v -- 【组件测试】中断控制器 intr_ctrl 的单元测试
//                    只例化 intr_ctrl，不跑 CPU / 微码 / 汇编；直接打它的 req_* 握手口
//                    （CPU 带中断的测试是另一套：intr_cpu.asm + intr_cpu_tb.v + run_intr_cpu.sh）
//
// 为什么单独测：intr_ctrl 的职责是"把 irq_lines 变成 intr/intr_id/isr_entry"，
//   和 CPU 微码那一堆东西无关。直接驱动它的 req_* 握手口，可以把
//   「电平/边沿触发」「使能门控」「优先级编码」「向量表」「软件触发/清除」
//   一条条钉死，不受取指时序干扰。
//
// ── 被测语义：两段式「触发脉冲 + 挂起标志」 ────────────────────────────────
//   * irq_trig : 每拍算出的触发脉冲。
//                电平源(trig=0)：线高 且 全局/单独使能 时，每拍为 1；
//                上跳沿源(trig=1)：只在线上跳那一拍为 1。
//   * irqs     : 挂起标志，`irqs <= irqs | irq_trig` 累积。
//                只由 **软件写 0x0c**（写 1 清对应位）或复位清除。
//   * intr = (irqs != 0)，intr_id 按 irqs 优先级编码。
//
//   由这两段式直接推出三条时序规则，本 tb 的每个用例都按它写：
//     1) 电平源一旦挂起，**撤线不会自动清**（这就是"挂起"的意义）；
//     2) 关掉 isr_en / isr_global_en 只是不再产生新脉冲，
//        **不会清掉已经挂起的位**（见 mask-keep）；
//     3) 所以用例之间要显式清场，而且必须**先撤线/关使能再写 0x0c** ——
//        线还拉着的时候清完，下一拍又会被 irq_trig 置起来。
//   clr_irqs() 就是第 3 条（写 0x0c = 0xFF 全清），用例开头几乎都会调它。
//
// ── 握手时序（从 intr_ctrl.v 读出来的，必须照它来）─────────────────────────
//   * 数据更新逻辑是 `always@(posedge clk)` 且只在 `status==st_ready` 时干活。
//     ★ 2026-10-02 单沿化改动：原来是 `always@(negedge clk)`，为了消掉
//       "negedge 触发器 → posedge 触发器" 的半周期（cross-edge）关键路径，
//       整个数据块已挪到 posedge（见 intr_ctrl.v 文件头）。于是：
//       - 写：posedge 拉 valid，**同一拍的 posedge** 就把数据写进去；
//       - 读：**同一拍的 posedge** 锁存 req_rdata，比原先晚半个周期；
//         但按 agent/握手总线协议.md §读操作，契约是"req_done=1 期间
//         req_rdata 稳定"，此改动不违约 —— 违约的是本 tb 原来在**同一个
//         posedge 的 active region** 里就读 req_rdata（NBA 还没落地）。
//         所以 bus_rd 在读之前加 `#1`，等这一拍的 NBA 落地。
//   * status 在 posedge clk 更新：st_ready→st_done 只要 req_valid。
//   一次事务仍是 3 拍：posedge 拉 valid → 同一拍 posedge 数据落地 + 见 req_done
//   → 撤 valid → posedge status 回 st_ready。bus_wr / bus_rd 就是这个节奏；
//   按"组合握手"的直觉去驱动的话，数据逻辑会在 st_done 档空转，一个寄存器
//   都写不进去。
//
// ── 用法 ──────────────────────────────────────────────────────────────────
//   make intr_ctrl_tb        # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
// 或手动（不依赖微码/汇编，任何目录都能跑）：
//   iverilog -I rtl-design -g 2012 -s intr_ctrl_tb -o /tmp/intr_ctrl_tb.vvp \
//            rtl-design/intr_ctrl.v test-instr/autotest/intr_ctrl_tb.v
//   vvp /tmp/intr_ctrl_tb.vvp +vcd=/tmp/intr_ctrl.vcd
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "INTRCTRL SUMMARY: <pass>/33 PASS, <fail> FAIL"
//   结论: "INTRCTRL RESULT: PASS" / "INTRCTRL RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module intr_ctrl_tb;

   localparam integer NCHK = 33;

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
   reg  [15:0] irq_lines = 0;   // 16 源（N_IRQ=16）

   wire        intr;
   wire [3:0]  intr_id;   // 4 位；无挂起 = 15（IRQ_NONE）
   wire [31:0] isr_entry;

   // 中断返回地址（寄存器本体在 DUT 里）：CPU 侧的两个组合输入 + 回送的寄存器值
   reg  [31:0] cpu_pc = 0;
   reg         iret_capture = 0;
   // iret 那一拍：让 DUT 把 isr_global_en 换成 iret_glb_en（0x3E4）
   reg         iret_restore = 0;
   wire [31:0] iret_addr;

   intr_ctrl dut(.clk(clk), .rst(rst),
                 .req_valid(req_valid), .req_ready(req_ready), .req_done(req_done),
                 .req_write(req_write), .req_addr(req_addr), .req_wdata(req_wdata),
                 .req_rdata(req_rdata), .status(status),
                 .irq_lines(irq_lines),
                 .intr(intr), .intr_id(intr_id), .isr_entry(isr_entry),
                 .cpu_pc(cpu_pc), .iret_capture(iret_capture),
                 .iret_restore(iret_restore), .iret_addr(iret_addr));

   reg [8*256-1:0] vcdpath;
   integer         npass = 0, nfail = 0;
   reg [31:0]      rd, rd2;
   integer         edge_ticks, sw_ticks;

   // 监视：真正到达 DUT 的"写 0x10"事务条数（证明写到了，与 irqs 结果无关）
   integer         mon_wr10 = 0;
   always @(negedge clk)
     if ((rst === 1'b0) && (status === 2'd0) && (req_valid === 1'b1) &&
         (req_write === 1'b1) && (req_addr === 32'h10))
       mon_wr10 = mon_wr10 + 1;

   // ---- 一次总线写：posedge 拉 valid，同一拍 posedge 落地，再 posedge 收尾 ----
   task bus_wr;
      input [31:0] a;
      input [31:0] d;
      begin
         @(posedge clk);
         req_valid <= 1'b1; req_write <= 1'b1; req_addr <= a; req_wdata <= d;
         @(posedge clk);                 // 本拍 posedge 已写进去（NBA）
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
         @(posedge clk);                 // 本拍 posedge 锁存 req_rdata（NBA）
         #1;                             // 等这一拍的 NBA 落地，才读得到新值
         d = req_rdata;
         req_valid <= 1'b0;
         @(posedge clk);
         #1;
      end
   endtask

   // ---- 清场：写 0x0c = 0xFF 把所有挂起位清掉 ----
   // 前提：调用前线已经拉低 / 使能已经关掉，否则下一拍 irq_trig 又置回来。
   task clr_irqs;
      begin
         bus_wr(32'h0c, 32'hFFFF);       // 16 位全清
      end
   endtask

   // ---- 脉冲一次"硬件捕获"：模拟 CPU 在中断被接受那一拍给的组合信号 ----
   //   在 negedge 摆好、posedge 被 DUT 采，避开与 posedge 采样 DUT 的竞争。
   task hw_capture;
      input [31:0] pc;
      begin
         @(negedge clk);
         cpu_pc = pc; iret_capture = 1'b1;
         @(posedge clk);              // ← DUT 在这一拍把它记下来
         @(negedge clk);
         iret_capture = 1'b0;
      end
   endtask

   // ---- 脉冲一次"iret"：模拟 CPU 执行到 iret 那一拍给的组合信号 ----
   task iret_pulse;
      begin
         @(negedge clk);
         iret_restore = 1'b1;
         @(posedge clk);              // ← DUT 在这一拍做 isr_global_en <= iret_glb_en
         @(negedge clk);
         iret_restore = 1'b0;
      end
   endtask

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-15s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-15s %0s", nm, note);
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
      reg [31:0] r00, r04, r08, r20, r2c, r3c;
      reg [31:0] ri, re, v0c, rmv;
      reg        lvl_before, hold_ok;
      integer    i;

      $display("=== intr_ctrl: 中断控制器单元测试（触发脉冲 + 挂起标志）===");

      // ── 复位 ──
      rst = 1; irq_lines = 8'h00;
      repeat (4) @(posedge clk);
      rst = 0;
      repeat (2) @(posedge clk);

      // ── 1) 复位默认值（irqs 必须是 0，不是 x）──
      bus_rd(32'h00, r00);
      bus_rd(32'h04, r04);
      bus_rd(32'h08, r08);
      bus_rd(32'h0c, v0c);
      chk("reset-defaults",
          (r00 === 32'h0) && (r04 === 32'h0) && (r08 === 32'h0) && (v0c === 32'h0) &&
          (intr === 1'b0) && (intr_id === 4'hF) && (isr_entry === 32'h0) &&
          (req_ready === 1'b1) && (req_done === 1'b0),
          $sformatf("0x00=0x%08X 0x04=0x%08X 0x08=0x%08X 0x0c=0x%08X intr=%b id=0x%X entry=0x%08X",
                    r00, r04, r08, v0c, intr, intr_id, isr_entry));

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
          $sformatf("0x04=0x%08X(A5) 0x08=0x%08X(2) 0x20=0x%08X(100) 0x2C=0x%08X(400)",
                    r04, r08, r20, r2c));

      // ── 3) 向量表地址必须 4 字节对齐 ──
      bus_wr(32'h22, 32'hDEADBEEF);      // 非对齐：不该写进去
      bus_rd(32'h20, rd); r20 = rd;
      chk("vec-align",
          (r20 === 32'h100),
          $sformatf("写 0x22 后 isr_addr[0]=0x%08X（期望仍 0x00000100 —— 0x22 未对齐应被忽略）", r20));

      // ── 4) 向量表最后一格 0x3C（index 7）应可写 ──
      bus_wr(32'h3c, 32'h00000077);
      bus_rd(32'h3c, rd); r3c = rd;
      chk("vec-edge",
          (r3c === 32'h77),
          $sformatf("isr_addr[7](0x3C)=0x%08X（期望 0x00000077）", r3c));

      // ── 5) 全局使能门控：global=0，线高也不该有 intr ──
      irq_lines = 8'h00;
      clr_irqs;
      bus_wr(32'h00, 32'h0);            // global off
      bus_wr(32'h04, 32'h01);           // en[0]
      bus_wr(32'h08, 32'h0);            // 电平触发
      irq_lines = 8'h01;
      repeat (5) @(posedge clk);
      chk("gate-global",
          (intr === 1'b0),
          $sformatf("isr_global_en=0 + irq_lines[0]=1 → intr=%b（期望 0：不产生触发脉冲）", intr));

      // ── 6) 单独使能掩码：global=1、isr_en=0，线高也不该有 intr ──
      // 注意先撤线再动 global：写 0x00 的那几拍 en[0] 还是旧值 1，
      // 线要还拉着就会先挂起一位，后面的掩码检查就被污染了。
      irq_lines = 8'h00;
      clr_irqs;
      bus_wr(32'h00, 32'h1);
      bus_wr(32'h04, 32'h0);
      irq_lines = 8'hFF;
      repeat (5) @(posedge clk);
      chk("gate-mask",
          (intr === 1'b0),
          $sformatf("isr_en=0 + irq_lines=FF → intr=%b（期望 0）", intr));

      // ── 7) 关掉 isr_en 不会清掉已经挂起的位（挂起标志语义）──
      irq_lines = 8'h00;
      clr_irqs;
      bus_wr(32'h04, 32'h01);
      irq_lines = 8'h01;
      repeat (5) @(posedge clk);        // 先让它挂起
      bus_wr(32'h04, 32'h00);           // 再关掉 en[0]
      repeat (5) @(posedge clk);
      chk("mask-keep",
          (intr === 1'b1),
          $sformatf("挂起后关掉 isr_en[0] → intr=%b（期望 1：屏蔽只挡新脉冲，要 0x0c 才清）", intr));

      // ── 8) 电平触发：线高 → intr/intr_id/isr_entry 全对 ──
      irq_lines = 8'h00;
      clr_irqs;
      bus_wr(32'h04, 32'h01);
      irq_lines = 8'h01;
      repeat (5) @(posedge clk);
      chk("level-live",
          (intr === 1'b1) && (intr_id === 4'h0) && (isr_entry === 32'h100),
          $sformatf("irq_lines[0]=1 → intr=%b id=0x%X entry=0x%08X（期望 1 / 0x0 / 0x00000100）",
                    intr, intr_id, isr_entry));

      // ── 9) 只读寄存器 0x10=中断号、0x14=中断入口 ──
      bus_rd(32'h10, rd); ri = rd;
      bus_rd(32'h14, rd); re = rd;
      chk("id-entry-read",
          (ri === 32'h0) && (re === 32'h100),
          $sformatf("读 0x10=0x%08X(期望0) 0x14=0x%08X(期望0x100)", ri, re));

      // ── 10) 电平源：线保持高时挂着；**撤线也不清**（要 0x0c）──
      repeat (20) @(posedge clk);
      hold_ok = (intr === 1'b1);
      irq_lines = 8'h00;
      repeat (5) @(posedge clk);
      chk("level-hold-drop",
          hold_ok && (intr === 1'b1),
          $sformatf("线保持高 20 拍 intr=1？%b；撤线 5 拍后 intr=%b（期望都 1：撤线不清挂起位）",
                    hold_ok, intr));

      // ── 11) 0x0c 读回挂起位 ──
      bus_rd(32'h0c, rd); v0c = rd;
      chk("irqs-read",
          (v0c[0] === 1'b1),
          $sformatf("挂起中读 0x0c = 0x%08X（期望 bit0=1）", v0c));

      // ── 12) 写 0x0c = 0xFF 全清 ──
      clr_irqs;
      bus_rd(32'h0c, rd); v0c = rd;
      chk("clr-all",
          (intr === 1'b0) && (v0c === 32'h0),
          $sformatf("0x0c=0xFF 后 intr=%b、读回=0x%08X（期望 0 / 0）", intr, v0c));

      // ── 13/14/15) 优先级编码 ──
      bus_wr(32'h04, 32'h24);           // 使能 irq2 与 irq5
      bus_wr(32'h08, 32'h00);           // 电平触发
      bus_wr(32'h28, 32'h00000C00);     // isr_addr[2] = 0xC00
      bus_wr(32'h34, 32'h00000F00);     // isr_addr[5] = 0xF00
      irq_lines = 8'h24;                // 2 和 5 同时来
      repeat (5) @(posedge clk);
      chk("prio-lo",
          (intr === 1'b1) && (intr_id === 4'h2) && (isr_entry === 32'hC00),
          $sformatf("irq2+irq5 同高 → id=0x%X entry=0x%08X（期望 0x2 / 0x00000C00，取小号）",
                    intr_id, isr_entry));

      irq_lines = 8'h00;                // 先撤线，再清（否则清不掉）
      clr_irqs;
      irq_lines = 8'h20;                // 只剩 5
      repeat (5) @(posedge clk);
      chk("prio-hi",
          (intr === 1'b1) && (intr_id === 4'h5) && (isr_entry === 32'hF00),
          $sformatf("只有 irq5 → id=0x%X entry=0x%08X（期望 0x5 / 0x00000F00）",
                    intr_id, isr_entry));

      irq_lines = 8'h00;
      clr_irqs;
      repeat (3) @(posedge clk);
      chk("prio-none",
          (intr === 1'b0) && (intr_id === 4'hF),
          $sformatf("无线高且已清 → intr=%b id=0x%X（期望 0 / 0xF）", intr, intr_id));

      // ── 16/17) 软件 0x10 / 0x0c 必须是"按位读写改写" ──
      bus_wr(32'h04, 32'h00);           // 全部关掉，避免电平源干扰
      irq_lines = 8'h00;
      clr_irqs;
      bus_wr(32'h10, 32'h00000005);     // 只置 bit0 与 bit2
      bus_rd(32'h0c, rd); rmv = rd;
      chk("rmw-set",
          (rmv === 32'h05),
          $sformatf("0x10=0x05 后读 0x0c = 0x%08X（期望 0x05：只置写 1 的位，bit1 仍为 0）", rmv));

      bus_wr(32'h0c, 32'h00000001);     // 只清 bit0
      bus_rd(32'h0c, rd); rmv = rd;
      chk("rmw-clear",
          (rmv === 32'h04),
          $sformatf("再写 0x0c=0x01 后读 0x0c = 0x%08X（期望 0x04：只清写 1 的位，bit2 保留）", rmv));

      // ── 18) 上跳沿触发：一个上升沿后应一直挂着（线保持高也不再触发）──
      bus_wr(32'h04, 32'h02);           // 只使能 irq1
      bus_wr(32'h08, 32'h02);           // irq1 改成上跳沿
      irq_lines = 8'h00;
      clr_irqs;
      repeat (3) @(posedge clk);
      edge_ticks = 0;
      irq_lines = 8'h02;                // ↑ 上升沿
      for (i = 0; i < 12; i = i + 1) begin
         @(posedge clk);
         if (intr === 1'b1) edge_ticks = edge_ticks + 1;
      end
      repeat (20) @(posedge clk);       // 线一直保持高
      chk("edge-latch",
          (intr === 1'b1),
          $sformatf("上升沿后 12 拍里 intr 高 %0d 拍、再等 20 拍后 intr=%b（期望一直挂着，等 0x0c 清）",
                    edge_ticks, intr));
      irq_lines = 8'h00;
      clr_irqs;

      // ── 19) 软件触发（写 0x10）：置起挂起位并保持 ──
      bus_wr(32'h08, 32'h00);           // 回到电平触发；软件触发与线无关
      bus_wr(32'h04, 32'h01);           // 使能 irq0
      irq_lines = 8'h00;
      clr_irqs;
      repeat (3) @(posedge clk);
      @(posedge clk);
      req_valid <= 1'b1; req_write <= 1'b1; req_addr <= 32'h10; req_wdata <= 32'h1;
      @(posedge clk);                   // 本拍 posedge 置 irqs[0]（NBA）
      req_valid <= 1'b0;
      #1;                               // 等 NBA 落地，下面第一拍就能数到 intr
      sw_ticks = 0;
      for (i = 0; i < 12; i = i + 1) begin
         if (intr === 1'b1) sw_ticks = sw_ticks + 1;
         @(posedge clk);
      end
      bus_rd(32'h0c, rd); v0c = rd;
      chk("swtrig-latch",
          (sw_ticks >= 12) && (v0c[0] === 1'b1),
          $sformatf("写 0x10 后 12 拍里 intr 高 %0d 拍、0x0c 读回 0x%08X（期望一直挂着、bit0=1）",
                    sw_ticks, v0c));

      // ── 20) 软件清除（写 0x0c）：把挂起位清掉 ──
      lvl_before = intr;
      bus_wr(32'h0c, 32'h00000001);
      repeat (3) @(posedge clk);
      chk("swtrig-clear",
          (lvl_before === 1'b1) && (intr === 1'b0),
          $sformatf("写 0x0c=0x01 前 intr=%b、写后 intr=%b（期望 1 → 0）", lvl_before, intr));

      // ── 21) iret_addr：复位默认值 ──
      //   前面 20 项从没碰过 0x3E0，也没给过捕获脉冲，所以它应该还是复位值。
      bus_rd(32'h3e0, rd);
      chk("addr-reset",
          (rd === 32'h0),
          $sformatf("复位后 0x3E0 读回 0x%08X（期望 0）", rd));

      // ── 22) iret_addr：软件读写（上下文切换就靠这一条写）──
      bus_wr(32'h3e0, 32'hA5A55A5A);
      bus_rd(32'h3e0, rd);
      chk("addr-rw",
          (rd === 32'hA5A55A5A),
          $sformatf("写 0x3E0=0xA5A55A5A 后读回 0x%08X（期望回环）", rd));

      // ── 23) iret_addr：硬件捕获（中断被接受那一拍）──
      hw_capture(32'h12345678);
      bus_rd(32'h3e0, rd);
      chk("addr-capture",
          (rd === 32'h12345678) && (iret_addr === 32'h12345678),
          $sformatf("给 cpu_pc=0x12345678 + 一拍脉冲后：0x3E0 读回 0x%08X、DUT 输出 0x%08X",
                    rd, iret_addr));

      // ── 24) iret_addr：同拍"硬件捕获 + 软件写" → 硬件优先 ──
      //   实际不可能撞（捕获要求 CPU 在取指），这条只锁住优先级不被动摇。
      @(negedge clk);
      cpu_pc       = 32'h11112222;
      iret_capture = 1'b1;
      req_valid    = 1'b1;
      req_write    = 1'b1;
      req_addr     = 32'h000003E0;
      req_wdata    = 32'h33334444;
      @(posedge clk);                 // ← 两者在这一拍同时被 DUT 看到
      @(negedge clk);
      iret_capture = 1'b0;
      req_valid    = 1'b0;
      repeat (2) @(posedge clk);      // status 回 st_ready
      bus_rd(32'h3e0, rd);
      chk("addr-prio",
          (rd === 32'h11112222),
          $sformatf("同拍 捕获=0x11112222 / 写=0x33334444 → 读回 0x%08X（期望捕获赢）", rd));

      // ── 25) iret_glb_en：复位默认值 ──
      //   前面 24 项从没碰过 0x3E4，应该还是复位值 —— **1**：iret 的语义是
      //   "返回之后中断是开的"，这就是"不写 0x3E4 的程序行为与从前完全一样"
      //   的保证（能走到 iret 的程序，global_en 本来就是 1）。
      bus_rd(32'h3e4, rd);
      chk("glben-reset",
          (rd === 32'h1),
          $sformatf("复位后 0x3E4 读回 0x%08X（期望 1）", rd));

      // ── 26) iret_glb_en：软件读写 ──
      bus_wr(32'h3e4, 32'h1);
      bus_rd(32'h3e4, rd);
      chk("glben-rw",
          (rd === 32'h1),
          $sformatf("写 0x3E4=1 后读回 0x%08X（期望 1）", rd));

      // ── 27) iret_glb_en：写它**不立刻**开中断，iret 那一拍才开 ──
      //   这是整条设计的要害：写 0x3E4 时 isr_global_en 还是 0 ⇒ 这几拍
      //   中断不可能被受理 ⇒ 恢复路径里没有"能被打断的窗口"。
      bus_wr(32'h00, 32'h0);            // 先确保全局中断是关的
      bus_wr(32'h3e4, 32'h1);
      bus_rd(32'h00, rd);               // 写完之后、iret 之前：应该还是 0
      iret_pulse;
      bus_rd(32'h00, rd2);              // iret 之后：1
      chk("glben-restore",
          (rd === 32'h0) && (rd2 === 32'h1),
          $sformatf("写 0x3E4=1 后 0x00 读到 0x%08X（期望 0，还没进 iret）；iret 后读到 0x%08X（期望 1）",
                    rd, rd2));

      // ── 28) iret_glb_en=0 ⇒ iret 不会去开中断（老路径不受影响）──
      bus_wr(32'h00, 32'h0);
      bus_wr(32'h3e4, 32'h0);
      iret_pulse;
      bus_rd(32'h00, rd);
      chk("glben-default",
          (rd === 32'h0),
          $sformatf("0x3E4=0 时 iret 后 0x00 读回 0x%08X（期望仍为 0）", rd));


      // ══ 29) 向量表扩到 16 项：最后一格 0x5C（index 15）可写 ══
      bus_wr(32'h5c, 32'h00001111);
      bus_rd(32'h5c, rd); r3c = rd;
      chk("vec-hi",
          (r3c === 32'h1111),
          $sformatf("isr_addr[15](0x5C)=0x%08X（期望 0x00001111）", r3c));

      // ══ 30) 向量表越界（index 16 → 0x60）应被忽略、读回 0 ══
      bus_wr(32'h60, 32'hDEADBEEF);
      bus_rd(32'h60, rd); r2c = rd;
      bus_rd(32'h5c, rd); r20 = rd;
      chk("vec-oob",
          (r2c === 32'h0) && (r20 === 32'h1111),
          $sformatf("写 0x60 后读回 0x%08X（期望 0）、0x5C 不受影响（0x%08X）", r2c, r20));

      // ══ 31/32/33) 16 源优先级、4 位中断号、高位 W1C ══
      //   选 irq3 与 irq11 两个"跨 8 位边界"的号：
      //     * 同高时必须是 3（号小者优先）；
      //     * 只剩 11 时 id 必须真的是 11（3 位 id 装不下 —— 这条专门守位宽）。
      irq_lines = 16'h0;
      clr_irqs;
      bus_wr(32'h00, 32'h1);                              // 全局开
      bus_wr(32'h04, (32'h1 << 11) | (32'h1 << 3));       // 使能 irq3 / irq11
      bus_wr(32'h08, 32'h0);                              // 电平触发
      bus_wr(32'h2c, 32'h00003000);                       // isr_addr[3]  = 0x3000
      bus_wr(32'h4c, 32'h00007000);                       // isr_addr[11] = 0x7000
      irq_lines = (16'h1 << 11) | (16'h1 << 3);
      repeat (5) @(posedge clk);
      chk("prio-wide",
          (intr === 1'b1) && (intr_id === 4'd3) && (isr_entry === 32'h3000),
          $sformatf("irq3+irq11 同高 → id=%0d entry=0x%08X（期望 3 / 0x3000）",
                    intr_id, isr_entry));

      irq_lines = 16'h1 << 11;                            // 先撤掉 irq3 的线
      bus_wr(32'h0c, 32'h1 << 3);                         // 再清 irq3 挂起
      repeat (5) @(posedge clk);
      chk("id-wide",
          (intr === 1'b1) && (intr_id === 4'd11) && (isr_entry === 32'h7000),
          $sformatf("撤 irq3 后只剩 irq11 → id=%0d entry=0x%08X（期望 11 / 0x7000）",
                    intr_id, isr_entry));

      irq_lines = 16'h0;
      bus_wr(32'h0c, 32'h1 << 11);                        // 清 irq11
      repeat (3) @(posedge clk);
      bus_rd(32'h0c, rd); v0c = rd;
      chk("clr-wide",
          (intr === 1'b0) && (v0c === 32'h0),
          $sformatf("W1C bit11 后 intr=%b、0x0c=0x%08X（期望 0 / 0）", intr, v0c));

      $display("    (实测: 边沿触发 12 拍窗口内 intr 高 %0d 拍; 软件触发 %0d 拍; 到达 DUT 的写 0x10 事务 %0d 条)",
               edge_ticks, sw_ticks, mon_wr10);
      $display("INTRCTRL SUMMARY: %0d/%0d PASS, %0d FAIL", npass, NCHK, nfail);
      if (nfail == 0)
        $display("INTRCTRL RESULT: PASS");
      else
        $display("INTRCTRL RESULT: FAIL (%0d/%0d 项不符)", nfail, NCHK);
      $finish;
   end

endmodule
