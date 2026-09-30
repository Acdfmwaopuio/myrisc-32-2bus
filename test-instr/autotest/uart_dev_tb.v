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
//   TC4 多字节顺序：连写 4 个不同字节，读回顺序一致
//   TC5 「一次读 = 恰好弹出一个」：写 2 个读 3 次，第 3 次得 0 且 rx_req=0
//   TC6 STAT：发送中 tx_busy=1/tx_ready=0，发完恢复
//   TC7 rx_full：不回读，一直写，FIFO 会满（2047 可用）且 STAT 报出来
//   TC8 保留偏移读回 0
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

   // ---- 总线主机 ----
   reg         valid = 1'b0, we = 1'b0;
   reg  [31:0] addr = 32'h0, wdata = 32'h0;
   wire [31:0] rdata;
   wire        ready, done;

   // ---- 环回 ----
   reg         loopback = 1'b1;
   wire        tx;
   wire        rx = loopback ? tx : 1'b1;

   wire        rx_req, tx_ready, baud_clk;

   uart_dev dut
     (
      .clk(clk), .rst(rst),
      .req_valid(valid), .req_we(we),
      .req_addr(addr), .req_wdata(wdata), .req_rdata(rdata),
      .req_ready(ready), .req_done(done),
      .tx(tx), .rx(rx),
      .rx_req(rx_req), .tx_ready(tx_ready),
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
   wire [10:0] occ = dut.fifo.queue_tail - dut.fifo.queue_head;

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
   integer k, w;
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
      $display("-- TC4 多字节顺序（先入先出）--");
      // TX 要一帧一帧发，所以每写一个要等 tx_ready 回来一点；
      // 这里靠握手：wr 会等 done，而 DATA 写是单周期的，
      // 所以显式等 tx_ready 再写下一个。
      for (k = 0; k < 4; k = k + 1) begin
         tmo = 0;
         while (!tx_ready && tmo < 200) begin @(negedge clk); tmo = tmo + 1; end
         wr(R_DATA, 32'h11 + k);
      end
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
      tmo = 0;
      while (!tx_ready && tmo < 200) begin @(negedge clk); tmo = tmo + 1; end
      wr(R_DATA, 32'h5A);
      tmo = 0;
      while (!tx_ready && tmo < 200) begin @(negedge clk); tmo = tmo + 1; end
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
      $display("-- TC6 发送中 tx_ready / tx_busy --");
      // 位周期调大到 51 拍（DIV=50）-> 一帧 510 拍，"发送中"窗口足够长。
      // （DIV=1 时一帧只有 20 拍，一次总线读的往返就过去了，测不到 busy。）
      wr(R_DIV, 32'd50);
      tmo = 0;
      while (!tx_ready && tmo < 2000) begin @(negedge clk); tmo = tmo + 1; end
      wr(R_DATA, 32'h3C);
      @(negedge clk);
      rd(R_STAT);
      chk("busy.txrdy", rdv[0] === 1'b0, "发送中 tx_ready=0");
      chk("busy.txbusy", rdv[2] === 1'b1, "发送中 tx_busy=1");
      tmo = 0;
      while (!tx_ready && tmo < 2000) begin @(negedge clk); tmo = tmo + 1; end
      rd(R_STAT);
      chk("busy.done", rdv[0] === 1'b1, "发完 tx_ready 回 1");

      //--------------------------------------------------------------------
      $display("-- TC7 rx_full：不回读，写满 FIFO（2047 可用）--");
      wr(R_DIV, 32'd1);			// 位周期 2 拍（DIV=0 的 1 拍一位 RX 收不稳，见文件头）
      // 清空已有的
      rd(R_DATA);
      rd(R_DATA);
      k = 0;
      tmo = 0;
      // 一直写，直到 STAT 报 rx_full（或超时）
      //
      // ⚠ 每次写 DATA 前必须等 tx_ready：TX 忙时写 DATA 这一笔是**直接丢弃**的
      //   （字节根本没发出去，也就不会环回进 RX FIFO）。不等的话 k 会数进两倍的
      //   写入次数 —— 踩过，k 正好 ≈ 2×2048。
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
      chk("full.count", (k > 1900) && (k < 2100),
          $sformatf("满之前收进了 %0d 个字节（FIFO 可用 2047）", k));

      //--------------------------------------------------------------------
      $display("-- TC8 保留偏移读回 0 --");
      rd(BASE + 32'h0C);
      chk("rsvd.zero", rdv === 32'h0, "未实现的偏移读回 0");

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
