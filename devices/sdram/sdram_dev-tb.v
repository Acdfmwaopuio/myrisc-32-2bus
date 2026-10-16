//=============================================================================
// sdram_dev-tb.v —— SDRAM 独立设备（握手总线从机）测试台
//
// 被测层次
// ---------------------------------------------------------------------------
//   本测试台自己当**主机**，按 agent/握手总线协议.md 的顺序直连设备：
//       等 ready → 抬 valid → 等 done（此刻收 rdata）→ 撤 valid → 等 ready
//   **不引入 bus_reg_slice / 北桥 / CPU** —— 这一轮只做"设备本身"。
//
//   DUT = sdram_dev
//         = hsb_sdram_win（**窗口层**：字节地址 + 非对齐可用）
//           → hsb_sdram（字级：对齐字 + 字节使能）
//           → sdram_32b（参考工程原件）
//         + hsb_sdram_cfg（配置口，独立端口）
//   颗粒行为模型 sdr_model 是**独立写的严格模型**，它自己检查命令真值表、
//   行激活/precharge、DQM 屏蔽、CAS 延迟、刷新间隔是否超过 tREFI —— 也就是说
//   刷新有没有被业务流量饿死，是**颗粒**说了算，不是适配器自己说。
//   另外它内部的存储阵列还兼当"地址/窗口对不对"的独立裁判（见 chk_model /
//   rd_win_chk / wr_win_chk）：只做 write-then-read 抓不到地址错与移位错。
//
// 时钟
// ---------------------------------------------------------------------------
//   clk       = 27.0MHz（周期 37.04ns）
//   clk_sdram = ~clk（180° 相移，对应参考工程 PLL 的 clkoutp）
//   颗粒在 SDRAM_CLK 上升沿采样，正好落在 clk 的下降沿。
//
// 每笔事务都带看门狗
// ---------------------------------------------------------------------------
//   等 ready / 等 done 都有拍数上限；超时说明总线挂死（真机上就是整机停住），
//   直接判 FAIL 并退出。负例 1（ready 不带 accepting → 刷新窗口里命令被丢）
//   就是靠这条看门狗报红的。
//=============================================================================
`timescale 1ns / 1ps

module sdram_dev_tb;

   // ---- 时钟：27.0MHz ----
   reg  clk = 1'b0;
   wire clk_sdram = ~clk;
   always #18.52 clk = ~clk;

   localparam real TCLK = 37.04;

   reg rst = 1'b1;

   // ---- 数据口（本测试台当主机，直连设备）----
   reg         d_valid   = 1'b0;
   reg         d_we      = 1'b0;
   reg  [31:0] d_addr    = 32'h0;
   reg  [31:0] d_wdata   = 32'h0;
   reg  [3:0]  d_byte_en = 4'hF;
   wire [31:0] d_rdata;
   wire        d_ready, d_done;
   wire [1:0]  d_status;

   // ---- 配置口（主机侧）----
   reg         c_valid = 1'b0;
   reg         c_we    = 1'b0;
   reg  [31:0] c_addr  = 32'h0;
   reg  [31:0] c_wdata = 32'h0;
   wire [31:0] c_rdata;
   wire        c_ready, c_done;
   wire [1:0]  c_status;

   // ---- 颗粒引脚 ----
   wire [31:0] SDRAM_DQ;
   wire [10:0] SDRAM_A;
   wire [1:0]  SDRAM_BA;
   wire        SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS, SDRAM_CLK, SDRAM_CKE;
   wire [3:0]  SDRAM_DQM;

   //========================================================================
   // 被测设备
   //========================================================================
   sdram_dev #(
      .FREQ (27_000_000)
   ) dut (
      .clk (clk), .clk_sdram (clk_sdram), .rst (rst),
      .d_valid (d_valid), .d_we (d_we), .d_addr (d_addr), .d_wdata (d_wdata),
      .d_byte_en (d_byte_en), .d_rdata (d_rdata), .d_ready (d_ready),
      .d_done (d_done), .d_status (d_status),
      .c_valid (c_valid), .c_we (c_we), .c_addr (c_addr), .c_wdata (c_wdata),
      .c_rdata (c_rdata), .c_ready (c_ready), .c_done (c_done), .c_status (c_status),
      .SDRAM_DQ (SDRAM_DQ), .SDRAM_A (SDRAM_A), .SDRAM_BA (SDRAM_BA),
      .SDRAM_nCS (SDRAM_nCS), .SDRAM_nWE (SDRAM_nWE), .SDRAM_nRAS (SDRAM_nRAS),
      .SDRAM_nCAS (SDRAM_nCAS), .SDRAM_CLK (SDRAM_CLK), .SDRAM_CKE (SDRAM_CKE),
      .SDRAM_DQM (SDRAM_DQM),
      .sdram_accepting (), .sdram_busy ()
   );

   //========================================================================
   // 颗粒模型（原样复用参考工程）—— 刷新/时序/屏蔽的独立裁判
   //========================================================================
   sdr_model #(
      .T_POWERUP_NS (200000),
      .T_REFI_NS    (15625)
   ) u_sdr (
      .SDRAM_CLK (SDRAM_CLK), .SDRAM_CKE (SDRAM_CKE), .SDRAM_nCS (SDRAM_nCS),
      .SDRAM_nRAS (SDRAM_nRAS), .SDRAM_nCAS (SDRAM_nCAS), .SDRAM_nWE (SDRAM_nWE),
      .SDRAM_A (SDRAM_A), .SDRAM_BA (SDRAM_BA), .SDRAM_DQM (SDRAM_DQM),
      .SDRAM_DQ (SDRAM_DQ)
   );

   //========================================================================
   // 计数 / 记分
   //========================================================================
   integer errors   = 0;
   integer chk_err  = 0;
   integer tmo;
   integer i, b, ba, r, c;
   integer n_txn    = 0;
   integer n_blk    = 0;

   reg [31:0] q;          // 最近一笔读到的数据
   reg [31:0] cq;         // 最近一笔配置口读到的数据
   reg [31:0] exp;
   real       t_a, t_b;
   real       burst_ns;
   real       t_burst0, t_burst1;
   integer    burst_n;

   localparam TMO_READY = 20000;   // 含上电 200us（5400 拍）
   localparam TMO_DONE  = 100;     // 正常一笔 ≤ 6 拍，刷新再让 5 拍

   function integer cyc_of;
      input real ns;
      begin
         cyc_of = $rtoi(ns / TCLK + 0.5);
      end
   endfunction

   //========================================================================
   // 主机模型：一笔数据口事务
   //   与协议文档的主机顺序一致；t_a..t_b 量的是"抬 valid 那一拍到看到 done
   //   那一拍"的拍数（就是设备对主机呈现的延迟）。
   //========================================================================
   task host_xfer;
      input        wr;
      input [31:0] a;
      input [31:0] wd;
      input [3:0]  be;
      begin
         // 对齐到一个 posedge 之后再判 ready，避免在沿上驱动造成竞争
         @(posedge clk);
         tmo = 0;
         while (!d_ready) begin
            @(posedge clk);
            tmo = tmo + 1;
            if (tmo > TMO_READY) begin
               $display("!! FAIL 等 req_ready 超时（控制器挂死/命令被丢）");
               fail_finish;
            end
         end
         t_a = $realtime;                       // 就在这个沿上开始
         #1 d_valid = 1'b1; d_we = wr; d_addr = a; d_wdata = wd; d_byte_en = be;

         tmo = 0;
         while (!d_done) begin
            @(posedge clk);
            tmo = tmo + 1;
            if (tmo > TMO_DONE) begin
               $display("!! FAIL 等 req_done 超时（命令可能被丢了）");
               fail_finish;
            end
         end
         t_b = $realtime;
         q   = d_rdata;                         // done 那拍收数

         #1 d_valid = 1'b0;                     // 撤 valid，设备才回空闲
         n_txn = n_txn + 1;
      end
   endtask

   task wr_w;
      input [31:0] a;
      input [31:0] d;
      begin host_xfer(1'b1, a, d, 4'hF); end
   endtask

   task wr_be;
      input [31:0] a;
      input [31:0] d;
      input [3:0]  be;
      begin host_xfer(1'b1, a, d, be); end
   endtask

   task rd_w;
      input [31:0] a;
      begin host_xfer(1'b0, a, 32'h0, 4'hF); end
   endtask

   task rd_chk;
      input [31:0]     a;
      input [31:0]     e;
      input [8*48-1:0] tag;
      begin
         rd_w(a);
         if (q !== e) begin
            errors = errors + 1;
            $display("  FAIL [%0s] addr=0x%06x expect=0x%08x got=0x%08x", tag, a, e, q);
         end
      end
   endtask

   //------------------------------------------------------------------------
   // **独立裁判**：和颗粒模型内部的存储阵列对拍
   //
   //   为什么需要它：只做"写进去再读回来"是抓不到**地址位接错**的 ——
   //   只要读写走的是同一个错地址，write-then-read 永远自洽。
   //   本任务直接查颗粒模型里那个字：写 addr 必须落在
   //       bank = addr[22:21] / row = addr[20:10] / col = addr[9:2]
   //   的位置上。地址位接反/移位/漏接，这一条立刻露。
   //   （第一版测试没有这一条，负例 nc3 就是靠它才报红的。）
   //------------------------------------------------------------------------
   task chk_model;
      input [31:0]     a;
      input [31:0]     e;
      input [8*48-1:0] tag;
      begin
         if (u_sdr.mem[a[22:21]][a[20:10]][a[9:2]] !== e) begin
            errors = errors + 1;
            $display("  FAIL [%0s] 颗粒阵列对拍 addr=0x%06x (bk=%0d row=0x%03x col=0x%02x) expect=0x%08x got=0x%08x",
                     tag, a, a[22:21], a[20:10], a[9:2], e,
                     u_sdr.mem[a[22:21]][a[20:10]][a[9:2]]);
         end
      end
   endtask

   task wr_chk;
      input [31:0]     a;
      input [31:0]     d;
      input [8*48-1:0] tag;
      begin
         wr_w(a, d);
         chk_model(a, d, tag);
      end
   endtask

   //========================================================================
   // 窗口语义（非对齐）的**独立裁判**
   //
   //   期望值不是"再读一遍设备"算出来的（那只能证明自洽），而是从两个地方来：
   //     * 读：直接从**颗粒模型的存储阵列**取 A/B 两个字，按窗口定义自己拼
   //           window = (A >> 8*off) | (B << (32-8*off))
   //     * 写：逐字节核对颗粒阵列 —— be[k]=1 的字节必须等于 d 的对应字节，
   //           be[k]=0 的字节必须**一个都没变**（含没被碰到的那个字）
   //   窗口定义见 hsb_sdram_win.v 文件头，与 ram_win_adapter.v 逐字一致。
   //   ⚠ tag 必须是 **ASCII**：中文串经任务端口传会被 iverilog 弄成乱码（实测）。
   //========================================================================
   task rd_win_chk;
      input [31:0]     a;
      input [8*48-1:0] tag;
      reg [22:0] ba, bb;
      reg [31:0] A, B, expw;
      begin
         ba   = {a[22:2], 2'b00};          // 字 A 的字节地址
         bb   = {a[22:2] + 21'd1, 2'b00};  // 字 B（窗口内回卷）
         A    = u_sdr.mem[ba[22:21]][ba[20:10]][ba[9:2]];
         B    = u_sdr.mem[bb[22:21]][bb[20:10]][bb[9:2]];
         expw = (A >> {a[1:0], 3'b000}) | (B << (6'd32 - {a[1:0], 3'b000}));
         host_xfer(1'b0, a, 32'h0, 4'hF);
         if (q !== expw) begin
            errors = errors + 1;
            $display("  FAIL [%0s] 窗口读 addr=0x%06x off=%0d expect=0x%08x got=0x%08x（A=0x%08x B=0x%08x）",
                     tag, a, a[1:0], expw, q, A, B);
         end
      end
   endtask

   task wr_win_chk;
      input [31:0]     a;
      input [31:0]     d;
      input [3:0]      be;
      input [8*48-1:0] tag;
      reg [22:0] ba, bb;
      reg [31:0] A0, B0, A1, B1;
      reg [7:0]  got, exp_byte, old_byte;
      integer    k;
      begin
         ba = {a[22:2], 2'b00};
         bb = {a[22:2] + 21'd1, 2'b00};
         A0 = u_sdr.mem[ba[22:21]][ba[20:10]][ba[9:2]];
         B0 = u_sdr.mem[bb[22:21]][bb[20:10]][bb[9:2]];
         host_xfer(1'b1, a, d, be);
         A1 = u_sdr.mem[ba[22:21]][ba[20:10]][ba[9:2]];
         B1 = u_sdr.mem[bb[22:21]][bb[20:10]][bb[9:2]];
         for (k = 0; k < 4; k = k + 1) begin
            if ((a[1:0] + k) < 4) begin
               got      = A1[8*(a[1:0]+k) +: 8];
               old_byte = A0[8*(a[1:0]+k) +: 8];
            end else begin
               got      = B1[8*(a[1:0]+k-4) +: 8];
               old_byte = B0[8*(a[1:0]+k-4) +: 8];
            end
            exp_byte = be[k] ? d[8*k +: 8] : old_byte;
            if (got !== exp_byte) begin
               errors = errors + 1;
               $display("  FAIL [%0s] 窗口写 addr=0x%06x be=%b 第%0d字节 expect=0x%02x got=0x%02x",
                        tag, a, be, k, exp_byte, got);
            end
         end
      end
   endtask

   //========================================================================
   // 主机模型：一笔配置口事务
   //========================================================================
   task cfg_xfer;
      input        wr;
      input [31:0] a;
      input [31:0] wd;
      begin
         @(posedge clk);
         tmo = 0;
         while (!c_ready) begin
            @(posedge clk);
            tmo = tmo + 1;
            if (tmo > 100) begin
               $display("!! FAIL 配置口 req_ready 超时");
               fail_finish;
            end
         end
         #1 c_valid = 1'b1; c_we = wr; c_addr = a; c_wdata = wd;
         tmo = 0;
         while (!c_done) begin
            @(posedge clk);
            tmo = tmo + 1;
            if (tmo > 100) begin
               $display("!! FAIL 配置口 req_done 超时");
               fail_finish;
            end
         end
         cq = c_rdata;
         #1 c_valid = 1'b0;
      end
   endtask

   task cfg_wr;
      input [31:0] a;
      input [31:0] d;
      begin cfg_xfer(1'b1, a, d); end
   endtask

   task cfg_rd;
      input [31:0] a;
      begin cfg_xfer(1'b0, a, 32'h0); end
   endtask

   //========================================================================
   // 失败即退出（负例跑起来就是靠这个报红，不必把后面全跑完）
   //========================================================================
   //   ⚠ 不要给它加 input 传字符串：中文串经任务端口传会被 iverilog 弄成乱码
   //     （实测 "等 req_ready..." 变成 "????? req_do..."），所以消息在调用点打。
   task fail_finish;
      begin
         errors = errors + 1;
         $display("");
         $display("==== 结果（提前终止）====");
         $display("  事务数 = %0d", n_txn);
         $display("  TB 错误 = %0d   颗粒模型错误 = %0d", errors, u_sdr.errors);
         $display("  RESULT: FAIL");
         $finish;
      end
   endtask

   //========================================================================
   // 协议契约检查（每拍，查**设备自己的**信号，不看主机侧）
   //   (A) 设备空闲、控制器能接单时，req_ready 必须**已经**抬起来 ——
   //       即 ready 是组合的、不等 valid（ready 打拍会让主机拿到过期 ready）
   //   (B) req_done 是**电平**：拉高后、主机撤 valid 之前不许自己落下
   //   (C) req_done=1 期间 req_rdata 必须稳定
   //========================================================================
   reg        done_p  = 1'b0;
   reg [31:0] rdata_p = 32'h0;

   always @(posedge clk) begin
      done_p  <= d_done;
      rdata_p <= d_rdata;

      if ((dut.u_data.status_r == 2'd0) && !dut.u_ctrl.accepting) n_blk = n_blk + 1;

      //   窗口层与字级层都空闲、控制器也 accepting 时，设备就必须报 ready
      //   —— 即「ready 是组合的、与 valid 无关」（打拍会让主机拿到过期 ready）
      if (!d_valid && (dut.u_win.state == 3'd0) &&
          (dut.u_data.status_r == 2'd0) && dut.u_ctrl.accepting && !d_ready) begin
         chk_err = chk_err + 1;
         $display("[%0t] 契约违规(A)：两层空闲且控制器 accepting=1，但 req_ready=0", $realtime);
      end
      if (done_p && !d_done && d_valid) begin
         chk_err = chk_err + 1;
         $display("[%0t] 契约违规(B)：req_done 在主机撤 valid 之前自己落下了", $realtime);
      end
      if (done_p && d_done && (rdata_p !== d_rdata)) begin
         chk_err = chk_err + 1;
         $display("[%0t] 契约违规(C)：req_done=1 期间 req_rdata 变了 0x%08x -> 0x%08x",
                  $realtime, rdata_p, d_rdata);
      end
   end

   //========================================================================
   // 测试主体
   //========================================================================
   integer    ref_before;
   integer    t_read, t_write;
   integer    t_rd_mis, t_wr_mis;
   reg [31:0] keep_a, keep_b, keep_c;
   reg [1023:0] vcdfile;

   initial begin
      if ($value$plusargs("vcd=%s", vcdfile)) begin
         $dumpfile(vcdfile);
         $dumpvars(0, sdram_dev_tb);
      end

      $display("=== SDRAM 独立设备（握手总线从机口）+ 颗粒模型 测试 ===");
      $display("    设备：sdram_dev = hsb_sdram + hsb_sdram_cfg + sdram_32b（参考工程原样）");
      $display("    主机：本测试台直连（不引入片/桥/CPU）");

      //--------------------------------------------------------------------
      // [0] 复位与初始化
      //--------------------------------------------------------------------
      rst = 1'b1;
      repeat (20) @(negedge clk);

      $display("[0] 复位与初始化");
      // 复位期间：数据口 ready 必须为 0（控制器还没配置完）；配置口独立，随时可用
      if (d_ready !== 1'b0) begin
         errors = errors + 1;
         $display("  FAIL 复位期间数据口 req_ready 不是 0");
      end
      if (c_ready !== 1'b1) begin
         errors = errors + 1;
         $display("  FAIL 复位期间配置口 req_ready 不是 1");
      end

      rst = 1'b0;
      t_a = $realtime;
      tmo = 0;
      while (!d_ready && tmo < TMO_READY) begin
         @(negedge clk);
         tmo = tmo + 1;
         if ((tmo == 200) && (d_ready !== 1'b0))
            $display("  ok  上电后数据口 ready 一直压着（控制器在等 200us + 配置序列）");
      end
      t_b = $realtime;
      if (!d_ready) begin
         $display("!! FAIL 初始化超时：数据口 ready 一直没抬起来");
         fail_finish;
      end
      $display("  初始化耗时 = %0d 拍（%.1f us；含控制器内部 200us 上电等待）",
               cyc_of(t_b - t_a), (t_b - t_a) / 1000.0);
      $display("  REF_PERIOD 复位默认 = %0d 拍 = %.2f us",
               dut.u_ctrl.ref_period, dut.u_ctrl.ref_period * TCLK / 1000.0);

      //--------------------------------------------------------------------
      // [1] 单字读写：同 row / 跨 row / 跨 bank / 窗口最高字
      //--------------------------------------------------------------------
      $display("[1] 单字读写（字对齐 + 字节使能全开）");
      wr_chk(32'h000000, 32'hA5A5_5A5A, "base");    rd_chk(32'h000000, 32'hA5A5_5A5A, "base");
      wr_chk(32'h000004, 32'h1234_5678, "word+1");  rd_chk(32'h000004, 32'h1234_5678, "word+1");
      wr_chk(32'h000400, 32'hDEAD_BEEF, "row+1");   rd_chk(32'h000400, 32'hDEAD_BEEF, "row+1");
      wr_chk(32'h200000, 32'hC0FF_EE00, "bank+1");  rd_chk(32'h200000, 32'hC0FF_EE00, "bank+1");
      wr_chk(32'h7FFFFC, 32'h55AA_55AA, "窗口末字"); rd_chk(32'h7FFFFC, 32'h55AA_55AA, "窗口末字");
      rd_chk(32'h000000, 32'hA5A5_5A5A, "base 重读");
      rd_chk(32'h000004, 32'h1234_5678, "word+1 重读");

      //--------------------------------------------------------------------
      // [2] 字节使能（写用；读永远返回整字）
      //--------------------------------------------------------------------
      $display("[2] 字节使能");
      wr_w (32'h000010, 32'h0000_0000);
      rd_chk(32'h000010, 32'h0000_0000, "clear");
      wr_be(32'h000010, 32'h0000_00AA, 4'b0001);
      rd_chk(32'h000010, 32'h0000_00AA, "be=0001");
      wr_be(32'h000010, 32'h0000_BB00, 4'b0010);
      rd_chk(32'h000010, 32'h0000_BBAA, "be=0010");
      wr_be(32'h000010, 32'h00CC_0000, 4'b0100);
      rd_chk(32'h000010, 32'h00CC_BBAA, "be=0100");
      wr_be(32'h000010, 32'hDD00_0000, 4'b1000);
      rd_chk(32'h000010, 32'hDDCC_BBAA, "be=1000");
      wr_be(32'h000010, 32'hFFFF_FFFF, 4'b0000);
      rd_chk(32'h000010, 32'hDDCC_BBAA, "be=0000 什么都不写");
      // 两个字节故意给**不同**的值：lane 顺序接反就会露出来
      wr_be(32'h000010, 32'h0012_3400, 4'b0110);
      chk_model(32'h000010, 32'hDD12_34AA, "be=0110 阵列对拍");
      rd_chk(32'h000010, 32'hDD12_34AA, "be=0110 两字节");

      //--------------------------------------------------------------------
      // [3] 地址位走查 bit2..22（字对齐）
      //--------------------------------------------------------------------
      $display("[3] 地址位走查 bit2..22");
      for (b = 2; b <= 22; b = b + 1)
        wr_chk(32'h1 << b, 32'hB000_0000 | (b * 7 + 3), "walk 阵列对拍");
      for (b = 2; b <= 22; b = b + 1)
        rd_chk(32'h1 << b, 32'hB000_0000 | (b * 7 + 3), "walk");

      //--------------------------------------------------------------------
      // [4] 铺开图案：4 bank × 4 row × 16 col
      //--------------------------------------------------------------------
      $display("[4] 图案：4 bank x 4 row x 16 col");
      for (ba = 0; ba < 4; ba = ba + 1)
        for (r = 0; r < 4; r = r + 1)
          for (c = 0; c < 16; c = c + 1) begin
             exp = ((ba * 64 + r * 16 + c + 1) ^ 32'h5A5A_0000);
             wr_chk((ba << 21) | (r << 10) | (c << 2), exp, "pattern 阵列对拍");
          end
      for (ba = 0; ba < 4; ba = ba + 1)
        for (r = 0; r < 4; r = r + 1)
          for (c = 0; c < 16; c = c + 1) begin
             exp = ((ba * 64 + r * 16 + c + 1) ^ 32'h5A5A_0000);
             rd_chk((ba << 21) | (r << 10) | (c << 2), exp, "pattern");
          end

      //--------------------------------------------------------------------
      // [5] 窗口契约：设备只吃 addr[22:0]（窗口须按 8MB 对齐）
      //     同一块内偏移在 0x0080_0000 / 0x0100_0000 这些"别名页"上必须命同字，
      //     且不能串到隔壁字。自己写自己读，不依赖前面测试留下的数据。
      //--------------------------------------------------------------------
      $display("[5] 8MB 窗口别名契约（addr[31:23] 被忽略）");
      wr_w(32'h00000C, 32'hAAAA_000C);
      wr_w(32'h000010, 32'hBBBB_0010);
      rd_chk(32'h0080_000C, 32'hAAAA_000C, "0x0080_000C -> 0x00000C");
      rd_chk(32'h0100_0010, 32'hBBBB_0010, "0x0100_0010 -> 0x000010");
      rd_chk(32'h0080_0010, 32'hBBBB_0010, "0x0080_0010 -> 0x000010");
      rd_chk(32'h00000C,    32'hAAAA_000C, "原地址没被扰动");
      rd_chk(32'h000010,    32'hBBBB_0010, "原地址没被扰动");

      //--------------------------------------------------------------------
      // [6] 配置口
      //--------------------------------------------------------------------
      $display("[6] 配置口");
      cfg_rd(32'h00);                                   // REF_PERIOD
      if (cq !== 32'd384) begin
         errors = errors + 1;
         $display("  FAIL REF_PERIOD 复位默认读回 0x%08x（期望 384）", cq);
      end else $display("  ok  REF_PERIOD 复位默认 = 384 拍");

      cfg_wr(32'h00, 32'd400);  cfg_rd(32'h00);
      if (cq !== 32'd400) begin
         errors = errors + 1; $display("  FAIL REF_PERIOD 写 400 读回 0x%08x", cq);
      end else $display("  ok  REF_PERIOD 写 400 读回 400");
      cfg_wr(32'h00, 32'd384);

      cfg_rd(32'h08);                                   // STATUS
      $display("  STATUS = 0x%08x（state=%0d busy=%0d init_done=%0d）",
               cq, cq[7:5], cq[0], cq[1]);
      if (cq[1] !== 1'b1) begin
         errors = errors + 1; $display("  FAIL STATUS.init_done 不是 1");
      end
      if (cq[0] !== 1'b0) begin
         errors = errors + 1; $display("  FAIL 空闲时 STATUS.busy 不是 0");
      end

      // 6c. REF_FORCE：写 1 强制刷一次，ref_done 必须 +1，读回恒 0
      ref_before = dut.u_ctrl.ref_done;
      cfg_wr(32'h04, 32'd1);
      tmo = 0;
      while ((dut.u_ctrl.ref_done == ref_before) && tmo < 1000) begin
         @(negedge clk); tmo = tmo + 1;
      end
      if (dut.u_ctrl.ref_done != (ref_before + 1)) begin
         errors = errors + 1;
         $display("  FAIL REF_FORCE 没生效：ref_done %0d -> %0d", ref_before, dut.u_ctrl.ref_done);
      end else $display("  ok  REF_FORCE 生效（%0d 拍内）", tmo);
      cfg_rd(32'h04);
      if (cq !== 32'h0) begin
         errors = errors + 1; $display("  FAIL REF_FORCE 读回应恒 0，实得 0x%08x", cq);
      end

      // 6d. REF_DONE 只读计数（寄存读会滞后 1 拍，允许差 0/1）
      cfg_rd(32'h0C);
      if (cq !== dut.u_ctrl.ref_done && cq !== (dut.u_ctrl.ref_done - 32'd1)) begin
         errors = errors + 1;
         $display("  FAIL REF_DONE 寄存器 0x%08x 与内部 %0d 差超过 1", cq, dut.u_ctrl.ref_done);
      end else $display("  ok  REF_DONE = %0d（内部 %0d）", cq, dut.u_ctrl.ref_done);

      // 6e. **严格译码**：0x10..0x1C 是未实现槽，读 0、写忽略
      cfg_wr(32'h00, 32'd384);
      cfg_rd(32'h10);  if (cq !== 32'h0) begin errors=errors+1; $display("  FAIL 0x10 读回 0x%08x（期望 0）", cq); end
      cfg_rd(32'h1C);  if (cq !== 32'h0) begin errors=errors+1; $display("  FAIL 0x1C 读回 0x%08x（期望 0）", cq); end
      cfg_wr(32'h10, 32'h1234_5678);      // 若松译码，这一笔会打到 0x00（REF_PERIOD）
      cfg_rd(32'h00);
      if (cq !== 32'd384) begin
         errors = errors + 1;
         $display("  FAIL 写 0x10 把 REF_PERIOD 改成了 0x%08x（松译码别名）", cq);
      end else $display("  ok  0x10 写忽略、读 0（严格译码，没别名到 0x00）");

      //--------------------------------------------------------------------
      // [7] 刷新完整性：写 3 个字 -> 等 40 次自动刷新 -> 读回
      //--------------------------------------------------------------------
      $display("[7] 刷新完整性（等 40 次自动刷新后读回）");
      wr_w(32'h000800, 32'h7777_7777);
      wr_w(32'h100000, 32'h8888_8888);
      wr_w(32'h3FFFFC, 32'h9999_9999);
      ref_before = dut.u_ctrl.ref_done;
      tmo = 0;
      while (((dut.u_ctrl.ref_done - ref_before) < 40) && (tmo < 100000)) begin
         @(negedge clk); tmo = tmo + 1;
      end
      if ((dut.u_ctrl.ref_done - ref_before) < 40) begin
         errors = errors + 1; $display("  FAIL 40 次自动刷新没等到");
      end else $display("  等了 %0d 拍，ref_done %0d -> %0d", tmo, ref_before, dut.u_ctrl.ref_done);
      rd_chk(32'h000800, 32'h7777_7777, "刷新后");
      rd_chk(32'h100000, 32'h8888_8888, "刷新后");
      rd_chk(32'h3FFFFC, 32'h9999_9999, "刷新后");

      //--------------------------------------------------------------------
      // [8] 小刷新周期压力：REF_PERIOD=48 拍（1.8us）
      //     300 笔读写混合，**每一笔都必须完成、数据必须对**
      //     —— 这条就是"刷新不会丢命令 / 不会被饿死"的正面证据；
      //        （负例 1 去掉 ready 的 accepting 门控，就会在这里挂死）
      //--------------------------------------------------------------------
      $display("[8] 小刷新周期压力（REF_PERIOD=48 拍，300 笔读写混合）");
      cfg_wr(32'h00, 32'd48);
      cfg_rd(32'h00);
      if (cq !== 32'd48) begin errors=errors+1; $display("  FAIL REF_PERIOD 写 48 读回 0x%08x", cq); end
      ref_before = dut.u_ctrl.ref_done;
      n_blk = 0;                    // 统计"数据口想接单、但控制器在刷新/配置"的拍数
      for (i = 0; i < 150; i = i + 1) begin
         exp = 32'hC0DE_0000 | i;
         wr_w((i << 2) & 32'h3F_FFFC, exp);
         rd_chk((i << 2) & 32'h3F_FFFC, exp, "stress");
      end
      $display("  期间自动刷新 %0d 次（%0d -> %0d）",
               dut.u_ctrl.ref_done - ref_before, ref_before, dut.u_ctrl.ref_done);
      if ((dut.u_ctrl.ref_done - ref_before) < 10) begin
         errors = errors + 1;
         $display("  FAIL 压力测试期间刷新次数太少（%0d），没测到刷新窗口",
                  dut.u_ctrl.ref_done - ref_before);
      end
      $display("  数据口被「控制器此刻不能接单」挡住 %0d 拍（主机在这里等 ready）", n_blk);
      if (n_blk == 0) begin
         // 测试有效性自检：如果一次都没被挡住，说明这个测试对"丢命令"这类
         // 错误根本没有检验力（nc1 就是靠这里被挡住的窗口才抓得住）
         errors = errors + 1;
         $display("  FAIL 刷新一次都没挡住数据口 —— 本压力测试没有检验力");
      end
      cfg_wr(32'h00, 32'd384);      // 改回默认

      //--------------------------------------------------------------------
      // [9] 计时
      //--------------------------------------------------------------------
      //   量的是**主机看到**的延迟：抬 valid 那一拍到 done 那一拍。
      //   拍数是 t_b - t_a，两者都取在时钟沿上，所以是整数拍。
      //--------------------------------------------------------------------
      $display("[9] 计时（1 拍 = %.2f ns）", TCLK);
      wr_w(32'h000020, 32'hEEEE_EEEE);
      burst_ns = 0.0; burst_n = 0;
      for (i = 0; i < 20; i = i + 1) begin
         rd_w(32'h000020);
         burst_ns = burst_ns + (t_b - t_a);
         burst_n = burst_n + 1;
      end
      t_read = cyc_of(burst_ns / burst_n);
      wr_w(32'h000020, 32'hEEEE_EEEE);
      burst_ns = 0.0; burst_n = 0;
      for (i = 0; i < 20; i = i + 1) begin
         wr_w(32'h000024, 32'hDDDD_0000 | i);
         burst_ns = burst_ns + (t_b - t_a);
         burst_n = burst_n + 1;
      end
      t_write = cyc_of(burst_ns / burst_n);
      $display("  单笔读延迟 = %0d 拍（控制器内部事务 5 拍 + 握手框 1 拍）", t_read);
      $display("  单笔写延迟 = %0d 拍（写没有完成脉冲，得等 busy 起来再落下，比读多 1 拍）",
               t_write);

      // 背靠背：连发 200 笔交替读写，量**总**拍数（含每笔之间的周转）
      //   ⚠ 别用 t_a/t_b 量总量 —— 它们被每一笔覆盖（本测试第一版就踩了这个）
      t_burst0 = $realtime;
      for (i = 0; i < 100; i = i + 1) begin
         wr_w((i << 2) & 32'h00FF_FFFC, 32'hA000_0000 | i);
         rd_w((i << 2) & 32'h00FF_FFFC);
      end
      t_burst1 = $realtime;
      burst_n   = 200;
      burst_ns  = (t_burst1 - t_burst0) / TCLK;
      $display("  背靠背 200 笔（读写交替）= %.0f 拍，%.2f 拍/笔，持续带宽 %.2f MB/s",
               burst_ns, burst_ns / burst_n, 4.0 * burst_n * 27.0 / burst_ns);
      $display("    平均延迟 %.2f 拍/笔；剩下 %.2f 拍是每笔之间等设备回 IDLE + ",
               (t_read + t_write) / 2.0,
               burst_ns / burst_n - (t_read + t_write) / 2.0);
      $display("    主机重新等到 ready 的周转（一台主机一次只发一笔时必须付）");

      //--------------------------------------------------------------------
      // [10] 窗口语义（非对齐访问）—— 由设备侧保证
      //--------------------------------------------------------------------
      $display("[10] 窗口语义：非对齐访问（期望值来自颗粒阵列，不看设备自己）");

      // 10a. 先把 0x400..0x43F 铺成已知字节图案（对齐字写）
      for (i = 0; i < 16; i = i + 1)
        wr_w(32'h400 + (i << 2), 32'hA5A5_0000 | i);

      // 10b. 非对齐读：off=1/2/3 × 5 个基地址
      //      —— 每一次都和「颗粒阵列里 A/B 两个字按窗口定义拼出来的值」对拍
      for (i = 0; i < 5; i = i + 1) begin
         rd_win_chk(32'h000400 + (i << 2) + 1, "off=1");
         rd_win_chk(32'h000400 + (i << 2) + 2, "off=2");
         rd_win_chk(32'h000400 + (i << 2) + 3, "off=3");
      end
      $display("  ok  非对齐读 15 笔：与颗粒阵列拼出的窗口逐字节一致");

      // 10c. 非对齐写（跨字，be=1111）：off=1/2/3 全字节，逐字节核对颗粒阵列
      //      同时验证没被碰到的字节一个都没变
      wr_win_chk(32'h000402, 32'h1122_3344, 4'hF, "cross off=2");
      wr_win_chk(32'h000405, 32'h5566_7788, 4'hF, "cross off=1");
      wr_win_chk(32'h00040B, 32'h99AA_BBCC, 4'hF, "cross off=3");
      $display("  ok  非对齐写（跨两个字）3 笔：逐字节核对通过");

      // 10d. 非对齐写但**不跨字**：strb_B==0，只动第一个字
      wr_win_chk(32'h000411, 32'h0000_00EE, 4'b0001, "noB off=1");
      wr_win_chk(32'h000412, 32'h0000_FF00, 4'b0010, "noB off=2");
      wr_win_chk(32'h000413, 32'h0000_00DD, 4'b0001, "noB off=3");
      wr_win_chk(32'h000415, 32'hAB00_0000, 4'b1000, "toB off=1");
      $display("  ok  非对齐写（不跨字）4 笔：只动该动的那个字");

      // 10e. be=0000 且非对齐：一次 no-op（什么都不写，颗粒阵列必须原样）
      wr_win_chk(32'h000417, 32'hFFFF_FFFF, 4'b0000, "be0 off=3");
      $display("  ok  非对齐 be=0000：no-op，颗粒阵列没变");

      // 10f. 窗口顶端回卷：0x7FFFFF（off=3）的第二个字必须是 word 0
      wr_w(32'h7FFFFC, 32'h1122_3344);
      wr_w(32'h000000, 32'h5566_7788);
      rd_win_chk(32'h7FFFFF, "wrap off=3");
      wr_win_chk(32'h7FFFFF, 32'hDEAD_BEEF, 4'hF, "wrap wr");
      rd_win_chk(32'h7FFFFF, "wrap rd back");
      rd_win_chk(32'h000000, "wrap w0");
      $display("  ok  窗口顶端自然回卷（idx+1 在 21 位里绕回 0）");

      // 10g. 计时：对齐 vs 非对齐
      burst_ns = 0.0; burst_n = 0;
      for (i = 0; i < 10; i = i + 1) begin
         host_xfer(1'b0, 32'h000401, 32'h0, 4'hF);
         burst_ns = burst_ns + (t_b - t_a); burst_n = burst_n + 1;
      end
      t_rd_mis = cyc_of(burst_ns / burst_n);
      burst_ns = 0.0; burst_n = 0;
      for (i = 0; i < 10; i = i + 1) begin
         host_xfer(1'b1, 32'h000401, 32'h1234_5678, 4'hF);
         burst_ns = burst_ns + (t_b - t_a); burst_n = burst_n + 1;
      end
      t_wr_mis = cyc_of(burst_ns / burst_n);
      $display("  非对齐读 = %0d 拍（对齐 %0d 拍）", t_rd_mis, t_read);
      $display("  非对齐写 = %0d 拍（对齐 %0d 拍）", t_wr_mis, t_write);
      $display("    （非对齐要 2 笔字事务 + 一次撤 valid/等 ready 的周转）");

      //--------------------------------------------------------------------
      // 结论
      //--------------------------------------------------------------------
      $display("");
      $display("==== 结果 ====");
      $display("  事务数 = %0d（数据口）", n_txn);
      $display("  自动刷新 = %0d 次，刷新最大间隔 = %0d（时间单位），tREFI 上限 = 15625",
               dut.u_ctrl.ref_done, u_sdr.t_max_gap);
      $display("  颗粒模型：ACT=%0d READ=%0d WRITE=%0d REFRESH=%0d",
               u_sdr.n_act, u_sdr.n_read, u_sdr.n_write, u_sdr.n_refresh);
      $display("  TB 错误 = %0d   契约违规 = %0d   颗粒模型错误 = %0d",
               errors, chk_err, u_sdr.errors);
      if (errors == 0 && chk_err == 0 && u_sdr.errors == 0)
         $display("  RESULT: PASS");
      else
         $display("  RESULT: FAIL");
      $finish;
   end

   // 全局超时保护
   initial begin
      #60000000;   // 60ms
      $display("!! 超时（60ms）—— 设备可能卡住了");
      $display("  RESULT: FAIL");
      $finish;
   end

endmodule
