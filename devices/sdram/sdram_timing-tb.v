//=============================================================================
// sdram_timing-tb.v —— 排查用：对齐读 / 非对齐读，逐拍打印**两层**内部时序
//
//   打印设备口（窗口层）与字级层两级的 valid/ready/done + 控制器状态，
//   用来把"对齐 7 拍 / 非对齐 15 拍到底花在哪"数清楚，别猜。
//   （第一版就是靠它发现"写比读多 1 拍"是 busy 落下晚一拍的采样延迟。）
//
// 跑法：
//   iverilog -g 2012 -s sdram_timing_tb -o /tmp/tt.vvp \
//       sdram_32b.v sdr_model.v hsb_sdram.v hsb_sdram_cfg.v hsb_sdram_win.v \
//       sdram_dev.v sdram_timing-tb.v && vvp /tmp/tt.vvp
//=============================================================================
`timescale 1ns / 1ps

module sdram_timing_tb;

   reg  clk = 1'b0;
   wire clk_sdram = ~clk;
   always #18.52 clk = ~clk;

   reg rst = 1'b1;

   reg         d_valid = 1'b0, d_we = 1'b0;
   reg  [31:0] d_addr = 32'h0, d_wdata = 32'h0;
   reg  [3:0]  d_byte_en = 4'hF;
   wire [31:0] d_rdata;
   wire        d_ready, d_done;
   wire [1:0]  d_status;

   wire [31:0] SDRAM_DQ;
   wire [10:0] SDRAM_A;
   wire [1:0]  SDRAM_BA;
   wire        SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS, SDRAM_CLK, SDRAM_CKE;
   wire [3:0]  SDRAM_DQM;

   sdram_dev #(.FREQ(27_000_000)) dut (
      .clk (clk), .clk_sdram (clk_sdram), .rst (rst),
      .d_valid (d_valid), .d_we (d_we), .d_addr (d_addr), .d_wdata (d_wdata),
      .d_byte_en (d_byte_en), .d_rdata (d_rdata), .d_ready (d_ready),
      .d_done (d_done), .d_status (d_status),
      .c_valid (1'b0), .c_we (1'b0), .c_addr (32'h0), .c_wdata (32'h0),
      .c_rdata (), .c_ready (), .c_done (), .c_status (),
      .SDRAM_DQ (SDRAM_DQ), .SDRAM_A (SDRAM_A), .SDRAM_BA (SDRAM_BA),
      .SDRAM_nCS (SDRAM_nCS), .SDRAM_nWE (SDRAM_nWE), .SDRAM_nRAS (SDRAM_nRAS),
      .SDRAM_nCAS (SDRAM_nCAS), .SDRAM_CLK (SDRAM_CLK), .SDRAM_CKE (SDRAM_CKE),
      .SDRAM_DQM (SDRAM_DQM), .sdram_accepting (), .sdram_busy ()
   );

   sdr_model #(.T_POWERUP_NS(200000), .T_REFI_NS(15625)) u_sdr (
      .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_nCS(SDRAM_nCS),
      .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_nWE(SDRAM_nWE),
      .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA), .SDRAM_DQM(SDRAM_DQM),
      .SDRAM_DQ(SDRAM_DQ)
   );

   integer        cyc = 0;
   always @(posedge clk) cyc <= cyc + 1;

   reg            dbg = 1'b0;
   real           t0;
   reg [8*12-1:0] ph = "idle";

   // 每个沿打印一行（显示的是**临沿之前**的值，也就是刚过去那一拍的状态）
   always @(posedge clk)
     if (dbg)
       $display("cyc=%0d %0s | 口 v=%b r=%b d=%b st=%0d | 字级 v=%b r=%b d=%b st=%0d | 控制器 st=%0d cyc=%0d dr=%b acc=%b",
                cyc, ph,
                d_valid, d_ready, d_done, d_status,
                dut.w_valid, dut.u_data.req_ready, dut.w_done, dut.u_data.status_r,
                dut.u_ctrl.state, dut.u_ctrl.cycle, dut.u_ctrl.data_ready,
                dut.u_ctrl.accepting);

   task one;
      input        wr;
      input [31:0] a;
      begin
         @(posedge clk);
         while (!d_ready) @(posedge clk);
         t0 = $realtime;
         ph = wr ? "WRITE" : "READ ";
         dbg = 1'b1;
         $display("---- %0s addr=0x%06x off=%0d 开始（这一拍抬 valid，t0=%0t）",
                  ph, a, a[1:0], t0);
         #1 d_valid = 1'b1; d_we = wr; d_addr = a; d_wdata = 32'h1234_5678;
         while (!d_done) @(posedge clk);
         $display("---- %0s addr=0x%06x 完成 t=%0t = %0.2f 拍  rdata=0x%08x",
                  ph, a, $realtime, ($realtime - t0) / 37.04, d_rdata);
         #1 d_valid = 1'b0;
         dbg = 1'b0;
         repeat (3) @(posedge clk);
      end
   endtask

   // 不打印、不计时的预备写：把两个相邻字先铺好，非对齐读才有确定的 A/B
   task poke;
      input [31:0] a;
      input [31:0] d;
      begin
         @(posedge clk);
         while (!d_ready) @(posedge clk);
         #1 d_valid = 1'b1; d_we = 1'b1; d_addr = a; d_wdata = d;
         while (!d_done) @(posedge clk);
         #1 d_valid = 1'b0;
      end
   endtask

   initial begin
      rst = 1'b1;
      repeat (20) @(negedge clk);
      rst = 1'b0;
      while (!d_ready) @(negedge clk);
      repeat (4) @(posedge clk);

      poke(32'h000020, 32'h1122_3344);
      poke(32'h000024, 32'hAABB_CCDD);

      one(1'b1, 32'h000020);        // 对齐写
      one(1'b0, 32'h000020);        // 对齐读
      one(1'b0, 32'h000021);        // 非对齐读（off=1 -> 两笔字事务）
      one(1'b1, 32'h000021);        // 非对齐写（跨两个字）
      $finish;
   end

endmodule
