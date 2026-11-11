//=============================================================================
// uart_dev_tb.v -- uart_dev（新串口设备）的组件级测试
//
//   bash test-instr/autotest/run_uart.sh
//
// 怎么测
// ------
//   **把 tx 接回 rx（环回）**，然后用总线当主机：写一个字节进去，等它从串口上
//   绕一圈回来，再从 DATA 读出来。这一条同时压到了：
//     TX 帧格式 → tx 引脚 → rx 引脚 → RX 采样/移位 → RX FIFO → 总线读
//   比"分别看 tx 波形、单独测 RX"更能说明问题，也不用在 tb 里写一个串口解码器。
//
//   波特率取小值（DIV=1，位周期 2 拍）让仿真快；DIV 的**值**本身另有专门用例。
//   ⚠ 不要图快用 DIV=0：uart_rx_std_impl 的 rx 有两级同步触发器，那 1 拍相位
//     偏差正好等于一个位周期，采样点压在跳变沿上，只有约一半的帧能收对。
//     这是器件的固有限制（真实链路 DIV 要远大于 2），不是设备 bug。
//
// 覆盖
// ----
//   TC1 复位：DIV 读回 116；STAT 的 tx_ready=1、rx_req=0、rx_empty=1
//   TC2 DIV 读写回环（1 / 233）
//   TC3 单字节环回：写 0xA5，等到 rx_req，读回来还是 0xA5
//        （同时也验 TX FIFO 空->非空后的**第一个字节**没发成旧值）
//   TC4 多字节顺序：连写 4 个不同字节（**不轮询 tx_ready**），读回顺序一致
//   TC5 「一次读 = 恰好弹出一个」：写 2 个读 3 次，第 3 次得 0 且 rx_req=0
//   TC6 TX FIFO：发送中 tx_busy=1，但 tx_ready 仍为 1（可继续写）；
//       发送中排队的字节按序发出
//   TC7 rx_full：不回读，一直写，RX FIFO 会满（2047 可用）且 STAT 报出来
//       （TX 侧也有 2047 缓冲，所以"写进总线的字节数"约 4094，不是 2047）
//       顺带验 +0x10 RXREM 满时为 0
//   TC8 只读寄存器写无效；TXWMK/RXWMK 可读写（+0x18/+0x1C）
//   TC11 中断水位寄存器：复位值 = 排空/收满，irq_tx/irq_rx 电平随之变化
//   TC9 TX FIFO 满：tx_ready=0；排走一帧后恢复 1；+0x0C TXREM 满 0 → 排走 ≥1
//   TC11 FIFO 剩余容量/常量寄存器（+0x0C/+0x10/+0x14）的复位值与边界
//
//   ⚠ 剩余容量的语义是 **空 = 2047、满 = 0**（"还能再装几个"），
//     不是"已经用了多少"；已用量 = FICAP - REM。见 uart_dev.v 文件头。
//=============================================================================
`timescale 1ns/1ps
module uart_dev_tb;

   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   // 新内存图：usart1 在 0xFFFF_F400（偏移 -0x0C00）
   localparam [31:0] BASE   = 32'hFFFF_F400;
   localparam [31:0] R_DATA = BASE + 32'h00;
   localparam [31:0] R_DIV  = BASE + 32'h04;
   localparam [31:0] R_STAT = BASE + 32'h08;
   localparam [31:0] R_TXREM = BASE + 32'h0C;	// TX FIFO 剩余可写字节数（只读）
   localparam [31:0] R_RXREM = BASE + 32'h10;	// RX FIFO 剩余可接收字节数（只读）
   localparam [31:0] R_FICAP = BASE + 32'h14;	// FIFO 可用容量常量（只读）
   localparam [31:0] R_TXWMK = BASE + 32'h18;	// TX 中断水位（复位 2047 = 排空）
   localparam [31:0] R_RXWMK = BASE + 32'h1C;	// RX 中断水位（复位 2047 = 收满）

   // ---- 总线主机 ----
   reg         valid = 1'b0, we = 1'b0;
   reg  [31:0] addr = 32'h0, wdata = 32'h0;
   wire [31:0] rdata;
   wire        ready, done;

   // ---- 环回 ----
   reg         loopback = 1'b1;
   wire        tx;
   wire        rx = loopback ? tx : 1'b1;

   wire        rx_req, tx_ready, tx_empty, baud_clk;
   wire        irq_rx, irq_tx;   // 两条独立的水位中断线（2026-11）

   uart_dev dut
     (
      .clk(clk), .rst(rst),
      .req_valid(valid), .req_we(we),
      .req_addr(addr), .req_wdata(wdata), .req_rdata(rdata),
      .req_ready(ready), .req_done(done),
      .tx(tx), .rx(rx),
      .rx_req(rx_req), .tx_ready(tx_ready),
      .tx_empty(tx_empty),
      .irq_rx(irq_rx), .irq_tx(irq_tx),
      .baud_clk(baud_clk)
      );

   //========================================================================
   // 记分
   //========================================================================
   integer npass = 0, nfail = 0;
   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-20s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-20s %0s", nm, note); end
      end
   endtask

   //========================================================================
   // 总线事务（等 ready → 抬 valid → 等 done → 撤 valid）
   //========================================================================
   reg [31:0] rdv;
   integer    tmo;

   task wr;
      input [31:0] a, d;
      begin
         @(negedge clk);
         addr = a; wdata = d; we = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!ready && tmo < 20) begin @(negedge clk); tmo = tmo + 1; end
         valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!done && tmo < 20) begin @(negedge clk); tmo = tmo + 1; end
         valid = 1'b0;
         @(negedge clk);
      end
   endtask

   task rd;
      input [31:0] a;
      begin
         @(negedge clk);
         addr = a; wdata = 32'h0; we = 1'b0;
         @(negedge clk);
         tmo = 0;
         while (!ready && tmo < 20) begin @(negedge clk); tmo = tmo + 1; end
         valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!done && tmo < 20) begin @(negedge clk); tmo = tmo + 1; end
         rdv = rdata;
         valid = 1'b0;
         @(negedge clk);
      end
   endtask

   // FIFO 里的字节数（白盒：unit test 直接看 fifo_ctrl 的读写指针）
   wire [10:0] occ = dut.rxf.queue_tail - dut.rxf.queue_head;

   // 等 RX 有数据（最多 maxc 拍）
   task wait_rx;
      input integer maxc;
      integer i;
      begin
         i = 0;
         while (!rx_req && i < maxc) begin @(negedge clk); i = i + 1; end
      end
   endtask

   // ⚠ 多字节时必须按**数量**等：`wait_rx` 只等到第 1 个字节就返回，
   //   连发 4 个字节时会以为"收齐了"，其实后面几个还在路上（踩过）。
   task wait_rx_n;
      input integer n;
      input integer maxc;
      integer i;
      begin
         i = 0;
         while ((occ < n) && (i < maxc)) begin @(negedge clk); i = i + 1; end
      end
   endtask

   // 把一个字节发出去并等它环回（返回是否在期限内收到）
   task send_and_wait;
      input [7:0] b;
      input integer maxc;
      begin
         wr(R_DATA, {24'h0, b});
         wait_rx(maxc);
      end
   endtask

   //========================================================================
   // TC10 用的监视器：TX FIFO 非空（还有排队字节）时 tx_empty 必须为 0。
   // 白盒看 dut.tx_fifo_empty —— 这是"两帧之间 busy 会有一拍为 0"那条坑的守门人。
   reg watch_txempty = 1'b0;
   reg early_txempty = 1'b0;
   always @(negedge clk)
     if (watch_txempty && !dut.tx_fifo_empty && tx_empty)
       early_txempty <= 1'b1;

   //========================================================================
   integer k, w;
   reg     fullflag;
   reg [7:0] got [0:3];

   initial begin
      $display("=== uart_dev_tb: 新串口设备（std-uart + 大 FIFO + 可配波特率）===");

      repeat (4) @(negedge clk);
      rst = 1'b0;
      repeat (2) @(negedge clk);

      //--------------------------------------------------------------------
      $display("-- TC1 复位值 --");
      rd(R_DIV);
      chk("reset.div", rdv[15:0] === 16'd116,
          "DIV 复位 116（13.5MHz 下 115200）");
      rd(R_STAT);
      chk("reset.txrdy", rdv[0] === 1'b1, "STAT.tx_ready=1");
      chk("reset.rxreq", rdv[1] === 1'b0, "STAT.rx_req=0");
      chk("reset.empty", rdv[4] === 1'b1, "STAT.rx_empty=1");
      // 新增的三个只读寄存器：空 FIFO 时剩余容量 = 容量常量 2047
      rd(R_TXREM);
      chk("reset.txrem", (rdv[10:0] === 11'd2047) && (rdv[31:11] === 21'h0),
          "TXREM 复位/空 = 2047，高位补 0");
      rd(R_RXREM);
      chk("reset.rxrem", rdv[10:0] === 11'd2047, "RXREM 复位/空 = 2047");
      rd(R_FICAP);
      chk("reset.ficap", rdv === 32'd2047, "FICAP = 2047");
      // 中断水位：复位 2047 = "排空 / 收满"（8051 TI/RI 语义）
      rd(R_TXWMK);
      chk("reset.txwmk", rdv === 32'd2047, "TXWMK 复位 = 2047（排空才中断）");
      rd(R_RXWMK);
      chk("reset.rxwmk", rdv === 32'd2047, "RXWMK 复位 = 2047（收满才中断）");
      // 两条中断线是**电平**：空闲（FIFO 全空）时 TX 条件成立、RX 不成立
      chk("reset.irqtx", irq_tx === 1'b1, "空闲 irq_tx=1（FIFO 空 = 排空条件成立）");
      chk("reset.irqrx", irq_rx === 1'b0, "空闲 irq_rx=0（没满）");

      //--------------------------------------------------------------------
      $display("-- TC2 DIV 读写回环 --");
      wr(R_DIV, 32'd1);
      rd(R_DIV);
      chk("div.w1", rdv[15:0] === 16'd1, "写 1 读回 1");
      wr(R_DIV, 32'd233);
      rd(R_DIV);
      chk("div.w233", rdv[15:0] === 16'd233, "写 233 读回 233（27MHz 下 115200）");

      //--------------------------------------------------------------------
      $display("-- TC3 单字节环回（DIV=1，位周期 2 拍）--");
      wr(R_DIV, 32'd1);
      send_and_wait(8'hA5, 200);
      chk("loop.rxreq", rx_req === 1'b1, "发一个字节后 rx_req 拉高");
      rd(R_DATA);
      chk("loop.data", rdv[7:0] === 8'hA5, "读回来还是 0xA5");

      //--------------------------------------------------------------------
      $display("-- TC4 多字节顺序（先入先出，不轮询 tx_ready）--");
      // 写 DATA 现在只是塞进 TX FIFO，连写不用等 tx_ready；
      // 发送器自己按帧把队首发出去（顺带验 TX FIFO 的顺序）。
      for (k = 0; k < 4; k = k + 1)
         wr(R_DATA, 32'h11 + k);
      wait_rx_n(4, 400);
      for (k = 0; k < 4; k = k + 1) begin
         rd(R_DATA);
         got[k] = rdv[7:0];
      end
      chk("fifo.order", (got[0] === 8'h11) && (got[1] === 8'h12) &&
                        (got[2] === 8'h13) && (got[3] === 8'h14),
          "4 个字节按写入顺序读出");

      //--------------------------------------------------------------------
      $display("-- TC5 一次读 = 恰好弹出一个 --");
      wr(R_DATA, 32'h5A);
      wr(R_DATA, 32'h5B);
      wait_rx_n(2, 400);
      rd(R_DATA);
      chk("pop.a", rdv[7:0] === 8'h5A, "第 1 次读 = 第 1 个字节");
      rd(R_DATA);
      chk("pop.b", rdv[7:0] === 8'h5B, "第 2 次读 = 第 2 个字节");
      rd(R_DATA);
      chk("pop.empty", rdv === 32'h0, "第 3 次读（已空）读回 0");
      chk("pop.rxreq0", rx_req === 1'b0, "读完 rx_req 落下");

      //--------------------------------------------------------------------
      $display("-- TC6 发送中：tx_busy=1，但 tx_ready 仍为 1（FIFO 有空间）--");
      // 位周期调大到 51 拍（DIV=50）-> 一帧 510 拍，"发送中"窗口足够长。
      // （DIV=1 时一帧只有 20 拍，一次总线读的往返就过去了，测不到 busy。）
      wr(R_DIV, 32'd50);
      wr(R_DATA, 32'h3C);
      @(negedge clk);
      rd(R_STAT);
      chk("busy.txbusy", rdv[2] === 1'b1, "发送中 tx_busy=1");
      chk("busy.txrdy", rdv[0] === 1'b1, "发送中 tx_ready 仍为 1（FIFO 有空间，可继续写）");
      // 发送中再写一个：进 FIFO 排队，等第一帧发完接着发
      wr(R_DATA, 32'h3D);
      wait_rx_n(2, 4000);
      rd(R_DATA);
      chk("busy.first", rdv[7:0] === 8'h3C, "发送中排队的字节：先写的先发");
      rd(R_DATA);
      chk("busy.second", rdv[7:0] === 8'h3D, "第二个字节按序发出");
      // RX 在停止位**中央**就收到字节了，TX 的 busy 还要再持续半个位周期，
      // 所以显式等 busy 落下再断言（DIV=50 时半个位 ≈ 255 拍）。
      tmo = 0;
      rd(R_STAT);
      while ((rdv[2] !== 1'b0) && (tmo < 4000)) begin
         rd(R_STAT);
         tmo = tmo + 1;
      end
      chk("busy.done", rdv[2] === 1'b0, "发完 tx_busy 落 0");

      //--------------------------------------------------------------------
      $display("-- TC7 rx_full：不回读，写满 RX FIFO（2047 可用）--");
      wr(R_DIV, 32'd1);			// 位周期 2 拍（DIV=0 的 1 拍一位 RX 收不稳，见文件头）
      // 清空已有的
      rd(R_DATA);
      rd(R_DATA);
      k = 0;
      tmo = 0;
      // 一直写，直到 STAT 报 rx_full（或超时）
      //
      // ⚠ 每次写 DATA 前仍必须等 tx_ready：现在 tx_ready = TX FIFO 未满；
      //   不等就写，会在 TX FIFO 满时丢字节（字节没发出去，也就不会环回进 RX）。
      //
      //   注意 k 不再是 ~2047：TX 侧也有 2047 字节缓冲，所以"已写进总线、还没
      //   环回到 RX"的字节最多 ~2047 个，k 会到 ~4094（实测 4096）。
      while (tmo < 60000) begin
         rd(R_STAT);
         if (rdv[3] === 1'b1) begin
            tmo = 99999;		// 用一个大值当"已满"标记
         end else begin
            w = 0;
            while (!tx_ready && w < 2000) begin @(negedge clk); w = w + 1; end
            wr(R_DATA, k[7:0]);
            k = k + 1;
            tmo = tmo + 1;
         end
      end
      chk("full.reached", tmo === 99999, "FIFO 最终报满（rx_full=1）");
      chk("full.count", (k > 4000) && (k < 4200),
          $sformatf("满之前收进了 %0d 个字节（RX 2047 + TX 缓冲 ~2047）", k));
      // RXREM 与白盒占用对拍：满 ⇒ 已用 2047 ⇒ 剩余 0
      rd(R_RXREM);
      chk("full.rxrem", rdv[10:0] === 11'd0, "RX 满时 RXREM = 0");
      chk("full.rem_model", rdv[10:0] === (11'd2047 - occ),
          $sformatf("RXREM 与白盒一致（occ=%0d, rem=%0d）", occ, rdv[10:0]));
      chk("full.irqrx", irq_rx === 1'b1, "RX 满 => irq_rx=1（收满水位电平）");

      //--------------------------------------------------------------------
      $display("-- TC8 只读寄存器写无效 / 中断水位可配 --");
      // ⚠ +0x18/+0x1C 现在是 TXWMK/RXWMK，窗口里 8 个槽已经全用满，
      //   "保留偏移"这条用例不再成立；改成验只读寄存器和水位寄存器。
      // 此刻 RX 是满的（TC7 灌满、之后没读过）→ 往 RXREM 写 0x7FF 应被忽略
      wr(R_RXREM, 32'h7FF);
      rd(R_RXREM);
      chk("ro.rxrem", rdv[10:0] === 11'd0, "写 RXREM 无效（RX 满，仍读回 0）");
      // 水位寄存器可读可写
      wr(R_TXWMK, 32'd1535);
      rd(R_TXWMK);
      chk("wmk.tx", rdv === 32'd1535, "TXWMK 写 1535 读回 1535");
      wr(R_RXWMK, 32'd1);
      rd(R_RXWMK);
      chk("wmk.rx", rdv === 32'd1, "RXWMK 写 1 读回 1");
      // 改完水位后条件跟着移动：RX 已收 2047 >= 1 => irq_rx 必然为 1。
      // ⚠ 这里**不判 irq_tx**：TC7 之后 TX 还在排空（DIV=1、一帧 20 拍），
      //   队列和 tx_busy 每几拍都在变，单拍断言必然是 flaky。TX 水位的动态
      //   行为由 run_uart_irq.sh 的端到端用例覆盖。
      chk("wmk.cond", irq_rx === 1'b1,
          "改 RXWMK=1 后 irq_rx 条件成立（RX 已满）");
      // 还原默认水位，后面的用例按"排空/收满"断言
      wr(R_TXWMK, 32'd2047);
      wr(R_RXWMK, 32'd2047);

      //--------------------------------------------------------------------
      $display("-- TC9 TX FIFO 满：tx_ready=0；排走一帧后恢复 1 --");
      // TC7 结束时 TX FIFO 里还排着 ~2047 个字节（RX 已满、不再回读）。
      // 这里把它补满，验证 tx_ready = "TX FIFO 未满" 这个语义及其恢复。
      // 关掉环回，免得 TX 继续发时又把 RX 灌满。
      loopback = 1'b0;
      // ⚠ DIV 调大（位周期 51 拍，一帧 510 拍）。DIV=1 时一帧只有 20 拍，比
      //   "读 STAT → 读 TXREM"这两笔总线事务还短：刚判到 tx_ready=0，下一次
      //   读 TXREM 时发送器已经排走一个字节了，满状态根本观察不到（2026-11
      //   实测就是这个假 FAIL，不是 RTL 问题）。
      wr(R_DIV, 32'd50);
      fullflag = 1'b0;
      tmo = 0;
      while (!fullflag && (tmo < 4000)) begin
         rd(R_STAT);
         if (rdv[0] === 1'b0) fullflag = 1'b1;
         else begin
            wr(R_DATA, 32'h00);
            tmo = tmo + 1;
         end
      end
      chk("txfull.reached", fullflag === 1'b1, "TX FIFO 写满后 tx_ready=0");
      rd(R_TXREM);
      chk("txfull.txrem", rdv[10:0] === 11'd0, "TX 满时 TXREM = 0");
      // 只读寄存器：写它不该有任何效果（若真被写进去，下一句会读回 0x7FF）
      wr(R_TXREM, 32'h7FF);
      rd(R_TXREM);
      chk("ro.txrem", rdv[10:0] === 11'd0, "写 TXREM 无效，仍读回 0");
      // 排走一个字节（一帧 20 拍）后，tx_ready 应恢复 1
      tmo = 0;
      while ((rdv[0] !== 1'b1) && (tmo < 2000)) begin
         rd(R_STAT);
         tmo = tmo + 1;
      end
      chk("txfull.recover", rdv[0] === 1'b1, "排走一个字节后 tx_ready 恢复 1");
      // DIV=50 时一帧 510 拍，而这里从"检测到 tx_ready=1"到读 TXREM 只隔
      // 几拍 → 期间最多排走 1 个字节，所以 TXREM 恰好是 1（满=0 的基础上 +1）。
      rd(R_TXREM);
      chk("txfull.rem", rdv[10:0] === 11'd1,
          $sformatf("排走一帧后 TXREM = %0d（应为 1）", rdv[10:0]));

      //--------------------------------------------------------------------
      $display("-- TC10 tx_empty（STAT[5]）：全部发完才为 1 --");
      // TC7/TC9 结束时 TX FIFO 里还排着上千个字节。先等它排空（DIV=1，一帧 20 拍）。
      // ⚠ 这一条正是"不能只看 tx_busy"的证据：FIFO 里还有排队字节时，tx_busy
      //   在两帧之间有一拍为 0；tx_empty 必须是 fifo_empty && !busy。
      loopback = 1'b0;
      wr(R_DIV, 32'd1);
      tmo = 0;
      while ((rdv[5] !== 1'b1) && (tmo < 200000)) begin
         rd(R_STAT);
         tmo = tmo + 1;
      end
      chk("txempty.idle", rdv[5] === 1'b1, "排空后 STAT[5]=1");
      chk("txempty.port", tx_empty === 1'b1, "端口 tx_empty 与 STAT[5] 一致");
      chk("txempty.idle2", rdv[2] === 1'b0 && rdv[0] === 1'b1,
          "空闲时 tx_busy=0 且 tx_ready=1");
      // 排空后：TXREM 回到容量 2047；RX FIFO 从 TC7 起一直是满的 → RXREM=0
      rd(R_TXREM);
      chk("txempty.txrem", rdv[10:0] === 11'd2047, "全部发完后 TXREM 回 2047");
      rd(R_RXREM);
      chk("txempty.rxrem", rdv[10:0] === 11'd0, "RX 仍满 → RXREM = 0");
      chk("txempty.irqtx", irq_tx === 1'b1, "TX 排空 => irq_tx=1");
      chk("txempty.irqrx", irq_rx === 1'b1, "RX 仍满 => irq_rx=1");

      // 写一个字节：发送期间 tx_empty 必须落 0，发完再回 1。
      wr(R_DATA, 32'h5A);
      tmo = 0;
      while ((rdv[2] !== 1'b1) && (tmo < 200)) begin rd(R_STAT); tmo = tmo + 1; end
      chk("txempty.sending", rdv[5] === 1'b0 && rdv[2] === 1'b1,
          "发送中 STAT[5]=0 且 tx_busy=1");
      tmo = 0;
      while ((rdv[5] !== 1'b1) && (tmo < 2000)) begin rd(R_STAT); tmo = tmo + 1; end
      chk("txempty.again", rdv[5] === 1'b1 && rdv[2] === 1'b0,
          "发完后 STAT[5] 回到 1 且 tx_busy=0");

      // 连写 3 个字节：期间只要 TX FIFO 非空，tx_empty 就不许为 1
      // （两帧之间那一拍 tx_busy=0 是历史踩过的坑，这条守着它）。
      early_txempty = 1'b0;
      watch_txempty = 1'b1;
      wr(R_DATA, 32'h11);
      wr(R_DATA, 32'h22);
      wr(R_DATA, 32'h33);
      tmo = 0;
      while ((rdv[5] !== 1'b1) && (tmo < 2000)) begin rd(R_STAT); tmo = tmo + 1; end
      watch_txempty = 1'b0;
      chk("txempty.noearly", early_txempty === 1'b0 && rdv[5] === 1'b1,
          "FIFO 有排队字节时 tx_empty 不会提前为 1");

      //--------------------------------------------------------------------
      if (nfail == 0)
        $display("\nUART SUMMARY: %0d PASS, 0 FAIL\nUART RESULT: PASS", npass);
      else
        $display("\nUART SUMMARY: %0d PASS, %0d FAIL\nUART RESULT: FAIL",
                 npass, nfail);
      $finish;
   end

   // 兜底超时
   initial begin
      #50000000;
      $display("!! uart_dev_tb 兜底超时");
      $display("\nUART RESULT: FAIL (hard timeout)");
      $finish;
   end

endmodule
