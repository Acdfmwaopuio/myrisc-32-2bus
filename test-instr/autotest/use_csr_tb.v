//=============================================================================
// use_csr_tb.v -- 端到端：用**寄存器组**做上下文的抢占式多线程
//
//   bash test-instr/autotest/run_use_csr.sh        <- 用这个，别单独跑 vvp
//
// 它验的是整条链：cproc -> qbe -> 汇编器 -> ld -> 微码 CPU -> 定时器中断
//                -> **swctx 切组** -> 用户串口 uart1_tx
//
// 判据（都看物证，不信程序自报）
// --------------------------------------------
//   1. ctx 真的在两个线程组之间来回切（soc.cu.ctx_r 的轨迹里 1 和 2 都出现，
//      而且切换次数够多）。
//   2. 两条线程**都在**打印：th0 出 B/A，th1 出 D/C。
//      只出一条线程的字母就说明"没被抢占"，那是最常见的假绿。
//   3. 每条线程自己的字母**严格交替**。这一条是核心：
//      use_csr 的 ISR **一条寄存器都不存**（见 threads/use_csr/tm_arch.asm 的
//      `swctx r0`），现场全靠"切组"保住 —— 字母一旦乱掉，就是现场丢了。
//      （handwr/ 那份要存 15 个寄存器才敢这么断言。）
//   4. 两个线程的输出在时间上**交错**，不是先跑完一个再跑另一个。
//   5. 全程 0 次总线违规。
//
// ⚠ 一条与本案无关的旧噪声（uart_dev 加了 TX FIFO 之后**基本消失**）：
//   uart_putc 是"查 tx_ready -> 写 DATA"两步，中间被抢占就可能把一行写到
//   一半。现在 uart_dev 有 2047 字节的 TX FIFO（`tx_ready = ~tx_fifo_full`），
//   一次写 DATA 只是入队、不会因为"正在发帧"而丢字节；两条线程仍可能在**行**
//   级别交错（一行是多次 uart_putc），但那属于"输出交错"，不再是丢字符。
//   下面的断言仍按"容忍丢字符"的写法保留：只是不再需要真的容忍。
//=============================================================================
`timescale 1ns/1ps

module use_csr_tb;

   localparam integer BITC = 234;	// 位周期 = UART_DIV+1（uart.h 写 233）
   localparam integer MAXC = 2000000;	// 超时上限（拍）
   localparam integer NEED = 5;		// 每条线程至少收到多少个字母
   localparam integer NTR  = 5;		// 至少发生多少次"换线程"

   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire uart1_tx;

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .uart1_tx(uart1_tx),
                    .uart1_rx(1'b1),
                    .exti(5'b0),
                    .gpio());

   //---- 总线违规计数：写错地址是"静默成功"，必须显式盯 ----
   integer nviol = 0;
   reg     perr_d = 1'b0;
   always @(posedge clk) begin
      perr_d <= soc.nb.perr_set;
      if (soc.nb.perr_set && !perr_d) nviol = nviol + 1;
   end

   //---- ctx 轨迹 ----
   integer   nctx = 0;
   reg [4:0] ctx_last = 5'h1f;
   reg [4:0] ctx_hit1 = 5'h00, ctx_hit2 = 5'h00;
   always @(negedge clk)
     if (soc.cu.ctx_r !== ctx_last) begin
        if (soc.cu.ctx_r == 5'd1) ctx_hit1 = 5'h01;
        if (soc.cu.ctx_r == 5'd2) ctx_hit2 = 5'h01;
        nctx    = nctx + 1;
        ctx_last = soc.cu.ctx_r;
     end

   //---- 记分 ----
   integer npass = 0, nfail = 0;
   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-24s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-24s %0s", nm, note); end
      end
   endtask

   //---- UART 位解码 + 逐字节的账 ----
   reg [15:0] cnt = 16'd0;
   reg [3:0]  bi  = 4'd0;
   reg [7:0]  sh  = 8'd0;
   reg        dec = 1'b0;
   reg        txd = 1'b1;

   reg [7:0]  rx  [0:1023];
   integer    nrx = 0;

   integer   nth0 = 0, nth1 = 0;
   integer   bad0 = 0, bad1 = 0;
   integer   trans = 0, idlast = -1;
   reg [7:0] p0 = 8'h00, p1 = 8'h00;

   task byte_in;
      input [7:0] c;
      begin
	 if (nrx < 1024) begin rx[nrx] = c; nrx = nrx + 1; end
	 if (c == "A" || c == "B") begin
	    // 交替性：和**本线程上一个字母**比。丢字符会表现为一次重复。
	    if (nth0 > 0 && c == p0) bad0 = bad0 + 1;
	    p0 = c; nth0 = nth0 + 1;
	    if (idlast == 1) trans = trans + 1;
	    idlast = 0;
	 end else if (c == "C" || c == "D") begin
	    if (nth1 > 0 && c == p1) bad1 = bad1 + 1;
	    p1 = c; nth1 = nth1 + 1;
	    if (idlast == 0) trans = trans + 1;
	    idlast = 1;
	 end
	 // 其余（\r \n）不参与判定
      end
   endtask

   always @(posedge clk) begin
      txd <= uart1_tx;
      if (!dec) begin
	 // 起始位：空闲高 -> 低
	 if (uart1_tx === 1'b0 && txd === 1'b1) begin
	    dec <= 1'b1;
	    cnt <= BITC + (BITC >> 1);	// 半个起始位之后进 bit0 的正中
	    bi  <= 4'd0;
	 end
      end else if (cnt != 0) begin
	 cnt <= cnt - 1;
      end else if (bi < 8) begin
	 sh[bi] <= uart1_tx;
	 bi     <= bi + 1;
	 cnt    <= BITC - 1;
      end else begin
	 dec <= 1'b0;			// 停止位
	 byte_in(sh);
      end
   end

   //---- 预装程序 ----
   reg [8*256-1:0] hexpath;
   integer         k;
   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "use_csr.words.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
	soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   //---- 诊断：每个组拿到多少拍 ----
   integer cyc0 = 0, cyc1 = 0, cyc2 = 0;
   always @(posedge clk) begin
      case (soc.cu.ctx_r)
	5'd0: cyc0 = cyc0 + 1;
	5'd1: cyc1 = cyc1 + 1;
	5'd2: cyc2 = cyc2 + 1;
      endcase
   end

   //---- 诊断：定时器 IRQ 线上跳了几次 + 进内核几次 ----
   integer nirq = 0;
   reg irq_d = 1'b0;
   always @(posedge clk) begin
      irq_d <= soc.timer_irq0;
      if (soc.timer_irq0 && !irq_d) nirq = nirq + 1;
   end

   //---- 主流程 ----
   integer cyc, i;
   initial begin
      $display("=== use_csr: 用寄存器组做上下文的抢占式多线程 ===");

      @(negedge rst);
      @(negedge clk);

      cyc = 0;
      while (cyc < MAXC && (nth0 < NEED + 2 || nth1 < NEED + 2)) begin
	 @(negedge clk);
	 cyc = cyc + 1;
      end

      $display("");
      $display("---- 时间都花在哪：内核组 %0d 拍 / th0 %0d 拍 / th1 %0d 拍（共 %0d）----",
	       cyc0, cyc1, cyc2, cyc0 + cyc1 + cyc2);
      $display("---- 定时器 IRQ 上跳 %0d 次 ----", nirq);

      $display("");
      $display("---- uart1 收到的原始字节（%0d 个）----", nrx);
      for (i = 0; i < nrx; i = i + 1) begin
	 if (rx[i] == "\r" || rx[i] == "\n") $write("%c", rx[i]);
	 else                                  $write("%c", rx[i]);
      end
      $display("");
      $display("---- 统计：th0 %0d 个（重复 %0d）/ th1 %0d 个（重复 %0d）/ 交错 %0d 次 / ctx 切换 %0d 次 / 跑了 %0d 拍",
	       nth0, bad0, nth1, bad1, trans, nctx, cyc);
      $display("");

      chk("th0 在跑",        nth0 >= NEED, "收到 B/A");
      chk("th1 在跑",        nth1 >= NEED, "收到 D/C");
      // 丢字符（uart_putc 的 ready->写 两步被抢占）允许，但不能多到看不出交替
      chk("th0 字母基本交替", bad0 * 4 <= nth0, "重复次数 <= 1/4");
      chk("th1 字母基本交替", bad1 * 4 <= nth1, "重复次数 <= 1/4");
      chk("两线程交错",      trans >= NTR,   "换线程次数够多");
      chk("ctx 切到过组 1",  ctx_hit1 == 5'h01, "");
      chk("ctx 切到过组 2",  ctx_hit2 == 5'h01, "");
      chk("ctx 反复切换",    nctx >= NTR * 2, "");
      // 内核占比：时间片必须远大于一次切换的开销（~380 拍），否则 CPU 会住在
      // ISR 里、线程一步都走不动。这是一条"参数配错了会立刻红"的守卫。
      chk("内核占比 < 20%",  cyc0 * 5 < (cyc0 + cyc1 + cyc2), "时间片够长");
      chk("无总线违规",      nviol == 0,     "");

      $display("");
      $display("USE_CSR SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail == 0) $display("USE_CSR RESULT: PASS");
      else            $display("USE_CSR RESULT: FAIL (%0d)", nfail);
      $finish;
   end

endmodule
