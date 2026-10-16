//=============================================================================
// owner_tb.v -- 【组件测试】北桥的所有权 mux + 违规通道 + bus_ctrl_reg
//
// 测什么（doc/dma-design.md §5.4 / §7.2 / §7.3）
// ---------------------------------------------
//   北桥现在是「两个主机口 + 十一个设备端口 + 每端口 2:1 所有权 mux」。
//   本 tb **绕开 CPU**，直接以两个总线主机的身份驱动 h0 / h1，所以能精确
//   指定"谁在什么时候访问哪个设备"，做 CPU 级联测做不到的用例：
//
//     * OWN 的复位值、可写位掩码、以及"恒 CPU"的五个设备真的钉死
//     * CPU 撞 DMA 的设备 / DMA 撞 CPU 的设备 —— 两条违规路径
//     * **违规绝不能拉停**：被拒的主机必须拿到 done=1/rdata=0，而不是干等
//     * 被违规拒绝时，设备端口**不发 valid**（设备没被碰过）
//     * PERR 粘滞 + W1C，且写 OWN 不会顺手清 PERR
//     * owner 锁存（§7.2）：事务在飞时改 OWN 不能撕裂事务
//
// 设备怎么搭
// ----------
//   d0 block0 / d1 data1 用**真的** ram_win_adapter（有真实延迟，才能测锁存）
//   d9 用**真的** bus_ctrl_reg（OWN/PERR 就是它的）
//   d2-d8 用本文件里的 dev_stub（记录"有没有被碰过"+"最后一次写的数据"）
//
// 运行
// ----
//   bash test-instr/autotest/run_owner.sh
//=============================================================================
`timescale 1ns/1ps
module owner_tb;

   //========================================================================
   // 时钟 / 复位
   //========================================================================
   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   //========================================================================
   // 地址常量（新内存图，doc/dma-design.md §3）
   //========================================================================
   localparam [31:0] A_BLOCK0 = 32'h0000_0000;
   localparam [31:0] A_DATA1  = 32'h0000_4000;
   localparam [31:0] A_INTR   = 32'hFFFF_F000;
   localparam [31:0] A_USART  = 32'hFFFF_F400;
   localparam [31:0] A_GPIO   = 32'hFFFF_F800;
   localparam [31:0] A_DMA    = 32'hFFFF_FC00;
   localparam [31:0] A_OWN    = 32'hFFFF_FC20;
   // SDRAM：数据窗口（设备 11）/ 配置口（设备 12，槽 26 = 0xFFFF_E800）
   localparam [31:0] A_SDRAM_WIN = 32'h0080_0000;
   localparam [31:0] A_SDRAM_CFG = 32'hFFFF_E800;
   localparam [31:0] A_PERR   = 32'hFFFF_FC24;

   // 设备号（位号 = 设备号）
   localparam [3:0]  D_BLOCK0 = 4'd0, D_DATA1 = 4'd1, D_INTR = 4'd5,
                     D_USART  = 4'd6, D_GPIO  = 4'd7, D_DMA  = 4'd8,
                    D_SDRAM  = 4'd11, D_SDRAMC = 4'd12,
                     D_BCTL   = 4'd9;

   //========================================================================
   // 主机口 0（CPU 侧）/ 主机口 1（DMA 侧）的驱动
   //========================================================================
   reg         h0_valid = 1'b0, h0_we = 1'b0;
   reg  [31:0] h0_addr = 32'h0, h0_wdata = 32'h0;
   reg  [3:0]  h0_be = 4'h0;
   wire        h0_ready, h0_done;
   wire [31:0] h0_rdata;

   reg         h1_valid = 1'b0, h1_we = 1'b0;
   reg  [31:0] h1_addr = 32'h0, h1_wdata = 32'h0;
   reg  [3:0]  h1_be = 4'h0;
   wire        h1_ready, h1_done;
   wire [31:0] h1_rdata;

   //========================================================================
   // 设备端口
   //========================================================================
   wire        d0_valid, d0_we, d0_ready, d0_done;
   wire [3:0]  d0_be;
   wire [31:0] d0_addr, d0_wdata, d0_rdata;

   wire        d1_valid, d1_we, d1_ready, d1_done;
   wire [3:0]  d1_be;
   wire [31:0] d1_addr, d1_wdata, d1_rdata;

   wire        d2_valid, d2_we, d2_ready, d2_done;
   wire [3:0]  d2_be;
   wire [31:0] d2_addr, d2_wdata, d2_rdata;

   wire        d3_valid, d3_we, d3_ready, d3_done;
   wire [3:0]  d3_be;
   wire [31:0] d3_addr, d3_wdata, d3_rdata;

   wire        d4_valid, d4_we, d4_ready, d4_done;
   wire [3:0]  d4_be;
   wire [31:0] d4_addr, d4_wdata, d4_rdata;

   wire        d5_valid, d5_we, d5_ready, d5_done;
   wire [3:0]  d5_be;
   wire [31:0] d5_addr, d5_wdata, d5_rdata;

   wire        d6_valid, d6_we, d6_ready, d6_done;
   wire [3:0]  d6_be;
   wire [31:0] d6_addr, d6_wdata, d6_rdata;

   wire        d7_valid, d7_we, d7_ready, d7_done;
   wire [3:0]  d7_be;
   wire [31:0] d7_addr, d7_wdata, d7_rdata;

   wire        d8_valid, d8_we, d8_ready, d8_done;
   wire [3:0]  d8_be;
   wire [31:0] d8_addr, d8_wdata, d8_rdata;

   wire        d9_valid, d9_we, d9_ready, d9_done;
   wire [3:0]  d9_be;
   wire [31:0] d9_addr, d9_wdata, d9_rdata;

   wire        d10_valid, d10_we, d10_ready, d10_done;
   wire [3:0]  d10_be;
   wire [31:0] d10_addr, d10_wdata, d10_rdata;

   wire        d11_valid, d11_we, d11_ready, d11_done;
   wire [3:0]  d11_be;
   wire [31:0] d11_addr, d11_wdata, d11_rdata;

   wire        d12_valid, d12_we, d12_ready, d12_done;
   wire [3:0]  d12_be;
   wire [31:0] d12_addr, d12_wdata, d12_rdata;

   //========================================================================
   // 所有权 / 违规
   //========================================================================
   wire [15:0] own;
   wire        perr_set, perr_is_dma, perr_is_cpu;
   wire [3:0]  perr_dev;

   //========================================================================
   // 北桥
   //========================================================================
   north_bridge_v2 nb(
      .clk(clk), .rst(rst),

      .h0_req_valid(h0_valid), .h0_req_we(h0_we),
      .h0_req_addr(h0_addr),   .h0_req_wdata(h0_wdata),
      .h0_req_byte_en(h0_be),
      .h0_req_ready(h0_ready), .h0_req_done(h0_done), .h0_req_rdata(h0_rdata),

      .h1_req_valid(h1_valid), .h1_req_we(h1_we),
      .h1_req_addr(h1_addr),   .h1_req_wdata(h1_wdata),
      .h1_req_byte_en(h1_be),
      .h1_req_ready(h1_ready), .h1_req_done(h1_done), .h1_req_rdata(h1_rdata),

      .own(own),
      .perr_set(perr_set), .perr_dev(perr_dev),
      .perr_is_dma(perr_is_dma), .perr_is_cpu(perr_is_cpu),

      .d0_valid(d0_valid), .d0_we(d0_we), .d0_byte_en(d0_be),
      .d0_addr(d0_addr), .d0_wdata(d0_wdata),
      .d0_ready(d0_ready), .d0_done(d0_done), .d0_rdata(d0_rdata),

      .d1_valid(d1_valid), .d1_we(d1_we), .d1_byte_en(d1_be),
      .d1_addr(d1_addr), .d1_wdata(d1_wdata),
      .d1_ready(d1_ready), .d1_done(d1_done), .d1_rdata(d1_rdata),

      .d2_valid(d2_valid), .d2_we(d2_we), .d2_byte_en(d2_be),
      .d2_addr(d2_addr), .d2_wdata(d2_wdata),
      .d2_ready(d2_ready), .d2_done(d2_done), .d2_rdata(d2_rdata),

      .d3_valid(d3_valid), .d3_we(d3_we), .d3_byte_en(d3_be),
      .d3_addr(d3_addr), .d3_wdata(d3_wdata),
      .d3_ready(d3_ready), .d3_done(d3_done), .d3_rdata(d3_rdata),

      .d4_valid(d4_valid), .d4_we(d4_we), .d4_byte_en(d4_be),
      .d4_addr(d4_addr), .d4_wdata(d4_wdata),
      .d4_ready(d4_ready), .d4_done(d4_done), .d4_rdata(d4_rdata),

      .d5_valid(d5_valid), .d5_we(d5_we), .d5_byte_en(d5_be),
      .d5_addr(d5_addr), .d5_wdata(d5_wdata),
      .d5_ready(d5_ready), .d5_done(d5_done), .d5_rdata(d5_rdata),

      .d6_valid(d6_valid), .d6_we(d6_we), .d6_byte_en(d6_be),
      .d6_addr(d6_addr), .d6_wdata(d6_wdata),
      .d6_ready(d6_ready), .d6_done(d6_done), .d6_rdata(d6_rdata),

      .d7_valid(d7_valid), .d7_we(d7_we), .d7_byte_en(d7_be),
      .d7_addr(d7_addr), .d7_wdata(d7_wdata),
      .d7_ready(d7_ready), .d7_done(d7_done), .d7_rdata(d7_rdata),

      .d8_valid(d8_valid), .d8_we(d8_we), .d8_byte_en(d8_be),
      .d8_addr(d8_addr), .d8_wdata(d8_wdata),
      .d8_ready(d8_ready), .d8_done(d8_done), .d8_rdata(d8_rdata),

      .d9_valid(d9_valid), .d9_we(d9_we), .d9_byte_en(d9_be),
      .d9_addr(d9_addr), .d9_wdata(d9_wdata),
      .d9_ready(d9_ready), .d9_done(d9_done), .d9_rdata(d9_rdata),

      .d10_valid(d10_valid), .d10_we(d10_we), .d10_byte_en(d10_be),
      .d10_addr(d10_addr), .d10_wdata(d10_wdata),
      .d10_ready(d10_ready), .d10_done(d10_done), .d10_rdata(d10_rdata),

      // SDRAM：设备 11（数据窗口）/ 设备 12（配置口）
      .d11_valid(d11_valid), .d11_we(d11_we), .d11_byte_en(d11_be),
      .d11_addr(d11_addr), .d11_wdata(d11_wdata),
      .d11_ready(d11_ready), .d11_done(d11_done), .d11_rdata(d11_rdata),

      .d12_valid(d12_valid), .d12_we(d12_we), .d12_byte_en(d12_be),
      .d12_addr(d12_addr), .d12_wdata(d12_wdata),
      .d12_ready(d12_ready), .d12_done(d12_done), .d12_rdata(d12_rdata)
   );

   //========================================================================
   // 设备：d9 = 真的 bus_ctrl_reg；d0/d1 = 真的 RAM；d2-d8 = 桩
   //========================================================================
   bus_ctrl_reg bctl(
      .clk(clk), .rst(rst),
      .req_valid(d9_valid), .req_we(d9_we),
      .req_addr(d9_addr), .req_wdata(d9_wdata),
      .req_rdata(d9_rdata), .req_ready(d9_ready), .req_done(d9_done),
      .own(own),
      .perr_set(perr_set), .perr_dev(perr_dev),
      .perr_is_dma(perr_is_dma), .perr_is_cpu(perr_is_cpu)
   );

   ram_win_adapter #(.AW(12)) dev_b0(
      .clk(clk), .rst(rst),
      .req_valid(d0_valid), .req_we(d0_we), .req_byte_en(d0_be),
      .req_addr(d0_addr), .req_wdata(d0_wdata),
      .req_rdata(d0_rdata), .req_done(d0_done), .req_ready(d0_ready)
   );

   ram_win_adapter #(.AW(10)) dev_d1(
      .clk(clk), .rst(rst),
      .req_valid(d1_valid), .req_we(d1_we), .req_byte_en(d1_be),
      .req_addr(d1_addr), .req_wdata(d1_wdata),
      .req_rdata(d1_rdata), .req_done(d1_done), .req_ready(d1_ready)
   );

   dev_stub st2(.clk(clk), .valid(d2_valid), .we(d2_we), .byte_en(d2_be),
                .addr(d2_addr), .wdata(d2_wdata),
                .rdata(d2_rdata), .done(d2_done), .ready(d2_ready));
   dev_stub st3(.clk(clk), .valid(d3_valid), .we(d3_we), .byte_en(d3_be),
                .addr(d3_addr), .wdata(d3_wdata),
                .rdata(d3_rdata), .done(d3_done), .ready(d3_ready));
   dev_stub st4(.clk(clk), .valid(d4_valid), .we(d4_we), .byte_en(d4_be),
                .addr(d4_addr), .wdata(d4_wdata),
                .rdata(d4_rdata), .done(d4_done), .ready(d4_ready));
   dev_stub st5(.clk(clk), .valid(d5_valid), .we(d5_we), .byte_en(d5_be),
                .addr(d5_addr), .wdata(d5_wdata),
                .rdata(d5_rdata), .done(d5_done), .ready(d5_ready));
   dev_stub st6(.clk(clk), .valid(d6_valid), .we(d6_we), .byte_en(d6_be),
                .addr(d6_addr), .wdata(d6_wdata),
                .rdata(d6_rdata), .done(d6_done), .ready(d6_ready));
   dev_stub st7(.clk(clk), .valid(d7_valid), .we(d7_we), .byte_en(d7_be),
                .addr(d7_addr), .wdata(d7_wdata),
                .rdata(d7_rdata), .done(d7_done), .ready(d7_ready));
   dev_stub st8(.clk(clk), .valid(d8_valid), .we(d8_we), .byte_en(d8_be),
                .addr(d8_addr), .wdata(d8_wdata),
                .rdata(d8_rdata), .done(d8_done), .ready(d8_ready));
   // d10 = 定时器端口（这里只是桩：定时器本身由 devices/timers/ 的 tb 测）
   dev_stub st10(.clk(clk), .valid(d10_valid), .we(d10_we), .byte_en(d10_be),
                 .addr(d10_addr), .wdata(d10_wdata),
                 .rdata(d10_rdata), .done(d10_done), .ready(d10_ready));
   // d11 = SDRAM 数据窗口 / d12 = SDRAM 配置口（SDRAM 本身由 devices/sdram/ 的 tb 测）
   dev_stub st11(.clk(clk), .valid(d11_valid), .we(d11_we), .byte_en(d11_be),
                 .addr(d11_addr), .wdata(d11_wdata),
                 .rdata(d11_rdata), .done(d11_done), .ready(d11_ready));
   dev_stub st12(.clk(clk), .valid(d12_valid), .we(d12_we), .byte_en(d12_be),
                 .addr(d12_addr), .wdata(d12_wdata),
                 .rdata(d12_rdata), .done(d12_done), .ready(d12_ready));

   //========================================================================
   // 记分
   //========================================================================
   integer npass = 0, nfail = 0;

   // 类型用 SystemVerilog 的 string、顺序用 (名, 条件, 注) —— 与 dma_tb.v /
   // dma_vs_cpu_tb.v 保持一致。写成 [255:0] 的话中文 note 在日志里会花屏，
   // 那样 README 里"输出格式给 LLM agent 解析"就废了（实测过）。
   task chk;
      input        string nm;
      input        ok;
      input        string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-22s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-22s %0s", nm, note);
         end
      end
   endtask

   reg [31:0] rd_val;
   integer    tmo;

   // ---- 主机口 0：写 ----
   task h0_wr;
      input [31:0] a, d;
      begin
         @(negedge clk);
         h0_addr = a; h0_wdata = d; h0_we = 1'b1; h0_be = 4'hF;
         @(negedge clk);
         tmo = 0;
         while (!h0_ready && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h0_valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!h0_done && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h0_valid = 1'b0;
         @(negedge clk);
      end
   endtask

   // ---- 主机口 0：读 ----
   task h0_rd;
      input [31:0] a;
      begin
         @(negedge clk);
         h0_addr = a; h0_wdata = 32'h0; h0_we = 1'b0; h0_be = 4'hF;
         @(negedge clk);
         tmo = 0;
         while (!h0_ready && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h0_valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!h0_done && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         rd_val = h0_rdata;
         h0_valid = 1'b0;
         @(negedge clk);
      end
   endtask

   // ---- 主机口 1：写 / 读（DMA 的身份）----
   task h1_wr;
      input [31:0] a, d;
      begin
         @(negedge clk);
         h1_addr = a; h1_wdata = d; h1_we = 1'b1; h1_be = 4'hF;
         @(negedge clk);
         tmo = 0;
         while (!h1_ready && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h1_valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!h1_done && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h1_valid = 1'b0;
         @(negedge clk);
      end
   endtask

   task h1_rd;
      input [31:0] a;
      begin
         @(negedge clk);
         h1_addr = a; h1_wdata = 32'h0; h1_we = 1'b0; h1_be = 4'hF;
         @(negedge clk);
         tmo = 0;
         while (!h1_ready && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         h1_valid = 1'b1;
         @(negedge clk);
         tmo = 0;
         while (!h1_done && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
         rd_val = h1_rdata;
         h1_valid = 1'b0;
         @(negedge clk);
      end
   endtask

   // PERR 的字段（§4.2）直接用位选择读，不包一层 function：
   //   [15] valid（W1C） [6] 内存设备 [5] CPU 违规 [4] DMA 违规 [3:0] 设备号

   reg [31:0] perr_v;
   integer    overlap_seen;

   //========================================================================
   // 主流程
   //========================================================================
   initial begin
      if ($test$plusargs("vcd")) begin
         $dumpfile("owner_tb.vcd");
         $dumpvars(0, owner_tb);
      end

      $display("=== owner_tb: 北桥所有权 mux + 违规通道 ===");

      // 先让 wide_ram 的 `ifdef sim 清零跑完，再预置数据 —— 同一个时间步里
      // 两个 initial 块的执行顺序在 Verilog 里是未定义的，直接写在前面有概率
      // 被清零覆盖。
      repeat (4) @(negedge clk);

      // 预置：data1[0] 一个可辨认的字（锁存用例要读它）
      dev_d1.ram.mem[0] = 32'hCAFE_BABE;
      dev_b0.ram.mem[0] = 32'h0000_1234;

      rst = 1'b0;
      repeat (2) @(negedge clk);

      //--------------------------------------------------------------------
      $display("-- TC1 复位值 = 全归 CPU --");
      h0_rd(A_OWN);
      chk("reset.own", rd_val[15:0] === 16'h0000, "复位后 OWN = 0（全 CPU）");
      chk("reset.latch", nb.own_lat === 13'h0000, "owner 锁存也全 0");

      //--------------------------------------------------------------------
      $display("-- TC2 可写位掩码 = 0x08DE（bit11 = SDRAM 数据口）--");
      h0_wr(A_OWN, 32'h0000_FFFF);
      h0_rd(A_OWN);
      chk("own.mask", rd_val[15:0] === 16'h08DE, "写 0xFFFF 只留下 0x08DE");

      //--------------------------------------------------------------------
      $display("-- TC3 CPU 撞 DMA 的设备（gpio）应被拒，且设备没被碰 --");
      // 先把 gpio 给 DMA
      h0_wr(A_OWN, 32'h0000_0080);              // own[7]=1
      h0_rd(A_OWN);
      chk("own.gpio.set", rd_val[7] === 1'b1, "own[7]=1（gpio 归 DMA）");

      st7.touch = 1'b0; st7.wrote = 1'b0;
      h0_rd(A_PERR);                             // 先清干净便于判定（W1C 见 TC6）
      h0_wr(A_PERR, 32'h0000_8000);
      h0_wr(A_GPIO, 32'h0000_DEAD);              // CPU 去写归 DMA 的 gpio
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("cpu.viol.valid", perr_v[15] === 1'b1, "PERR.valid=1");
      chk("cpu.viol.dev", perr_v[3:0] === D_GPIO, "违规设备号 = 7 (gpio)");
      chk("cpu.viol.who", perr_v[5] === 1'b1, "违规方标记为 CPU");
      chk("cpu.viol.notdma", perr_v[4] === 1'b0, "不是 DMA 违规");
      chk("cpu.viol.periph", perr_v[6] === 1'b0, "标记为外设（非内存）");
      chk("cpu.viol.untouched", st7.touch === 1'b0, "gpio 端口没收到 valid");

      //--------------------------------------------------------------------
      $display("-- TC4 违规不能拉停：被拒的主机必须拿到 done=1/rdata=0 --");
      // 上面 h0_wr(A_GPIO,...) 正常返回了（没超时）就说明没拉停；
      // 再显式读一次，确认读也被拒且返回 0。
      h0_wr(A_PERR, 32'h0000_8000);
      h0_rd(A_GPIO);
      chk("cpu.viol.rd0", rd_val === 32'h0000_0000, "被拒的读返回 rdata=0");

      //--------------------------------------------------------------------
      $display("-- TC5 DMA 撞 CPU 的设备（usart1）--");
      h0_wr(A_PERR, 32'h0000_8000);
      st6.touch = 1'b0;
      h1_wr(A_USART, 32'h0000_1234);             // own[6]=0，归 CPU
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("dma.viol.valid", perr_v[15] === 1'b1, "PERR.valid=1");
      chk("dma.viol.dev", perr_v[3:0] === D_USART, "违规设备号 = 6 (usart1)");
      chk("dma.viol.who", perr_v[4] === 1'b1, "违规方标记为 DMA");
      chk("dma.viol.untouched", st6.touch === 1'b0, "usart1 端口没收到 valid");

      //--------------------------------------------------------------------
      $display("-- TC5b SDRAM：数据口（11）可归 DMA；配置口（12）恒 CPU --");
      // 复位后两个口都归 CPU：DMA 撞数据口应被拒
      h0_wr(A_PERR, 32'h0000_8000);
      st11.touch = 1'b0;
      h1_wr(A_SDRAM_WIN, 32'h0000_1234);
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("sdram.dma.viol", (perr_v[15] === 1'b1) && (perr_v[3:0] === D_SDRAM),
          "DMA 撞数据口(own[11]=0)被拒，设备号 11");
      chk("sdram.viol.untouched", st11.touch === 1'b0, "被拒时端口没收到 valid");

      // 把数据口交给 DMA（own[11]=1 在掩码里，写得进去）
      h0_wr(A_OWN, 32'h0000_0800);
      h0_rd(A_OWN);
      chk("sdram.own.set", rd_val[11] === 1'b1, "own[11]=1（数据口归 DMA）");
      st11.touch = 1'b0;
      h1_wr(A_SDRAM_WIN, 32'h0000_5678);
      chk("sdram.dma.ok", st11.touch === 1'b1, "归 DMA 后它的写到达了设备 11");

      // 此时 CPU 撞数据口 → 违规（设备号 11）
      h0_wr(A_PERR, 32'h0000_8000);
      h0_wr(A_SDRAM_WIN, 32'h0000_9ABC);
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("sdram.cpu.viol", (perr_v[15] === 1'b1) && (perr_v[3:0] === D_SDRAM),
          "数据口归 DMA 后 CPU 撞它被拒，设备号 11");

      // 配置口：own[12] 不在掩码里 ⇒ 写 0xFFFF 也置不上，DMA 永远拿不到
      h0_wr(A_PERR, 32'h0000_8000);
      st12.touch = 1'b0;
      h1_wr(A_SDRAM_CFG, 32'h0000_0001);
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("sdramc.dma.viol", (perr_v[15] === 1'b1) && (perr_v[3:0] === D_SDRAMC),
          "配置口恒 CPU：DMA 撞它被拒，设备号 12");
      chk("sdramc.viol.untouched", st12.touch === 1'b0, "被拒时配置口没收到 valid");

      //--------------------------------------------------------------------
      $display("-- TC6 DMA 写归它自己的 gpio 应当成功 --");
      // ⚠ 这里显式把 gpio 交给 DMA：本用例原来靠 TC3 留下的 own[7]=1，
      //   任何插在 TC3/TC6 之间的用例（比如 TC5b）只要动过 OWN 就会把它打断。
      //   自足比"记住前面的副作用"可靠。
      h0_wr(A_OWN, 32'h0000_0080);              // own[7]=1（gpio 归 DMA）
      h0_rd(A_OWN);
      chk("dma.gpio.own", rd_val[7] === 1'b1, "own[7]=1（gpio 归 DMA）");
      h0_wr(A_PERR, 32'h0000_8000);
      st7.touch = 1'b0; st7.wrote = 1'b0; st7.last = 32'h0;
      h1_wr(A_GPIO, 32'h0000_BEEF);
      chk("dma.gpio.touched", st7.touch === 1'b1, "gpio 端口收到 valid");
      chk("dma.gpio.wrote", st7.wrote === 1'b1, "是一笔写事务");
      chk("dma.gpio.data", st7.last  === 32'hBEEF, "写出的数据 = 0xBEEF");
      h0_rd(A_PERR);
      chk("dma.gpio.noviol", rd_val[15] === 1'b0, "合法访问不产生违规");

      //--------------------------------------------------------------------
      $display("-- TC7 PERR 粘滞 + W1C，且写 OWN 不会顺手清 PERR --");
      h0_wr(A_GPIO, 32'h0000_1);                 // 制造一次 CPU 违规
      h0_rd(A_PERR);
      chk("perr.sticky", rd_val[15] === 1'b1, "违规后 valid=1");
      h0_wr(A_OWN, 32'h0000_0000);               // 写 OWN（清掉 gpio 的授权）
      h0_rd(A_PERR);
      chk("perr.notclearedbyown", rd_val[15] === 1'b1, "写 OWN 不清 PERR");
      h0_wr(A_PERR, 32'h0000_8000);              // W1C
      h0_rd(A_PERR);
      chk("perr.w1c", rd_val[15] === 1'b0, "写 1 清掉 valid");
      chk("perr.w1c.dev", rd_val[3:0] === 4'h0, "设备号也一并清零");

      //--------------------------------------------------------------------
      $display("-- TC8 恒 CPU 的五个设备真的钉死 --");
      h0_wr(A_OWN, 32'h0000_FFFF);
      h0_rd(A_OWN);
      chk("fixed.block0", rd_val[0] === 1'b0, "block0(bit0) 永远读回 0");
      chk("fixed.intr", rd_val[5] === 1'b0, "intr_ctrl(bit5) 永远读回 0");
      chk("fixed.dma", rd_val[8] === 1'b0, "dma_ctrl(bit8) 永远读回 0");
      chk("fixed.bctl", rd_val[9] === 1'b0, "bus_ctrl(bit9) 永远读回 0");
      chk("fixed.timer", rd_val[10] === 1'b0, "timers(bit10) 永远读回 0");
      chk("fixed.others", rd_val[1] === 1'b1 && rd_val[4] === 1'b1 && rd_val[6] === 1'b1
          && rd_val[7] === 1'b1, "可归 DMA 的位正常置 1");

      // DMA 去碰 block0（硬连线 CPU）必须违规
      h0_wr(A_PERR, 32'h0000_8000);
      h1_rd(A_BLOCK0);
      chk("fixed.block0.dma", rd_val === 32'h0, "DMA 读 block0 被拒、返回 0");
      h0_rd(A_PERR);
      perr_v = rd_val;
      chk("fixed.block0.perr", perr_v[3:0] === D_BLOCK0 && perr_v[4] === 1'b1, "违规设备号=0、违规方=DMA");

      //--------------------------------------------------------------------
      $display("-- TC9 owner 锁存：事务在飞时改 OWN 不能撕裂（§7.2）--");
      // 授权 data1 给 DMA，然后起一笔 DMA 读；等 d1_valid 真的起来之后
      // （= 事务在飞）再让 CPU 把 own[1] 清零。锁存必须保住这笔事务。
      h0_wr(A_OWN, 32'h0000_0002);               // own[1]=1 → data1 归 DMA
      h0_rd(A_OWN);
      chk("latch.granted", rd_val[1] === 1'b1, "own[1]=1（data1 归 DMA）");
      h0_wr(A_PERR, 32'h0000_8000);

      overlap_seen = 0;
      @(negedge clk);
      h1_addr = A_DATA1; h1_wdata = 32'h0; h1_we = 1'b0; h1_be = 4'hF;
      @(negedge clk);
      while (!h1_ready) @(negedge clk);
      h1_valid = 1'b1;
      // 等事务真的在飞（设备端口 valid 起来），这正是锁存生效的窗口
      tmo = 0;
      while (!d1_valid && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
      chk("latch.inflight", d1_valid === 1'b1, "DMA 对 data1 的事务确实在飞");

      // 就在这一刻，CPU 把 own[1] 清零（组合 mux 如果不锁存，此刻就会撕裂）
      h0_addr = A_OWN; h0_wdata = 32'h0000_0000; h0_we = 1'b1; h0_be = 4'hF;
      @(negedge clk);
      h0_valid = 1'b1;
      @(negedge clk);
      if (d1_valid === 1'b1) overlap_seen = 1;
      h0_valid = 1'b0;

      // 等 DMA 那笔事务收工
      tmo = 0;
      while (!h1_done && tmo < 50) begin @(negedge clk); tmo = tmo + 1; end
      chk("latch.data", h1_rdata === 32'hCAFE_BABE, "事务期间改 OWN，读回的数据仍然正确（没被撕裂）");
      chk("latch.overlap", overlap_seen === 1, "改 OWN 与在飞事务确实重叠（否则这条用例是空跑）");
      h1_valid = 1'b0;
      @(negedge clk);

      // 事务结束后锁存应当跟随新值
      repeat (2) @(negedge clk);
      chk("latch.release", nb.own_lat[1] === 1'b0, "事务结束后锁存跟随 own[1]=0");

      //--------------------------------------------------------------------
      repeat (5) @(negedge clk);
      if (nfail == 0)
        $display("\nOWNER SUMMARY: %0d PASS, 0 FAIL\nOWNER RESULT: PASS", npass);
      else
        $display("\nOWNER SUMMARY: %0d PASS, %0d FAIL\nOWNER RESULT: FAIL",
                 npass, nfail);
      $finish;
   end

   // 兜底超时
   initial begin
      #2000000;
      $display("!! owner_tb 超时（很可能是被违规拉停了）");
      $display("\nOWNER RESULT: FAIL (timeout)");
      $finish;
   end

endmodule

//============================================================================
// dev_stub -- 记录"有没有被碰过 / 最后写的是什么"的极简从机
//   用来验证"被违规拒绝时设备端口不发 valid"。
//============================================================================
module dev_stub(
   input        clk,
   input        valid,
   input        we,
   input [3:0]  byte_en,
   input [31:0] addr,
   input [31:0] wdata,
   output       ready,
   output       done,
   output [31:0] rdata
);
   reg        touch = 1'b0;
   reg        wrote = 1'b0;
   reg [31:0] last  = 32'h0;

   always @(posedge clk) begin
      if (valid) begin
         touch <= 1'b1;
         // byte_en=0 的写是无效事务（真实从机也会忽略），顺手把这个端口用起来，
         // 免得它是个"连了不看"的死输入
         if (we && byte_en != 4'h0) begin
            wrote <= 1'b1;
            last  <= wdata;
         end
      end
   end

   assign ready = 1'b1;
   assign done  = valid;
   assign rdata = last;
endmodule
