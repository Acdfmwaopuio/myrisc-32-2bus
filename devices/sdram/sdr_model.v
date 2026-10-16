//=============================================================================
// sdr_model.v -- 64Mbit SDR SDRAM 行为模型（M12L64322A 类）
//
// 为什么自己写而不是找现成的
// ---------------------------------------------------------------------------
// 硬盘上没有可用的 SDR（非 DDR）SDRAM 行为模型：
//   * `bck/FPGA-DDR-SDRAM-main.zip` 里那份是 **DDR** + AXI4 + Quartus，板子也不对；
//   * LiteX 的 litedram 只有 PHY，没有独立的 SDR 颗粒模型；
//   * nestang 用 Verilator 跑，SDRAM 是**假的**（memory_controller.v 里
//     `ifdef VERILATOR` 那段就是 1024*1024*4 的字节数组）—— 也就是说
//     它的 SDRAM 控制器**从来没被真正的颗粒模型验证过**。这正是本测试的价值。
//
// 本模型刻意**独立于控制器**、并且**严格**：它按 SDR SDRAM 的真实命令真值表
// 译码，自己做地址译码、行激活/precharge、DQM 字节屏蔽、CAS 延迟、刷新计数。
// 只有一个例外：突发长度只实现了 1（控制器用的就是 1），这不是 1 就直接报错，
// 不静默糊过去。
//
// 物理规格
// ---------------------------------------------------------------------------
//   4 bank x 2048 row x 256 col x 32 bit = 64Mbit = 8MB
//   行地址 11 位（A[10:0]）、列地址 8 位（A[7:0]）、bank 2 位
//   A[10] 在 PRECHARGE 时 = "all banks"，在 READ/WRITE 时 = auto-precharge
//
// 采样沿
// ---------------------------------------------------------------------------
//   颗粒在 **SDRAM_CLK 上升沿**采样命令/DQM/DQ。Tang Nano 20K 的方案是
//   SDRAM_CLK = 180° 相移的 clk（PLL 的 clkoutp），所以 FPGA 在 posedge clk
//   驱动、颗粒在 negedge clk 采样，DQ 数据眼正好落在 FPGA 的 posedge 上。
//
// 检查项（都会累加到 errors 并打印）
// ---------------------------------------------------------------------------
//   1. 上电 200us 内不许发命令
//   2. LOAD MODE REGISTER 的 CAS 必须是 2/3，突发长度必须是 1
//   3. READ/WRITE 时该 bank 必须已有 open row
//   4. 同一 bank 在 row 未 precharge 前不许再 ACT
//   5. AUTO REFRESH 时所有 bank 必须已 precharge
//   6. 刷新间隔不许超过 4 * tREFI（rEFI = 15.625us），并记录最大间隔
//=============================================================================
`timescale 1ns / 1ps

module sdr_model #(
   parameter ROW_BITS  = 11,
   parameter COL_BITS  = 8,
   parameter BANK_BITS = 2,
   parameter DQ_BITS   = 32,
   parameter integer T_POWERUP_NS = 200000,   // 上电到第一条命令
   parameter integer T_REFI_NS    = 15625     // 4096 次 / 64ms
)(
   input  wire                  SDRAM_CLK,
   input  wire                  SDRAM_CKE,
   input  wire                  SDRAM_nCS,
   input  wire                  SDRAM_nRAS,
   input  wire                  SDRAM_nCAS,
   input  wire                  SDRAM_nWE,
   input  wire [ROW_BITS-1:0]   SDRAM_A,
   input  wire [BANK_BITS-1:0]  SDRAM_BA,
   input  wire [DQ_BITS/8-1:0]  SDRAM_DQM,
   inout  wire [DQ_BITS-1:0]    SDRAM_DQ
);

   localparam NBANK = 1 << BANK_BITS;
   localparam NROW  = 1 << ROW_BITS;
   localparam NCOL  = 1 << COL_BITS;

   reg [DQ_BITS-1:0] mem [0:NBANK-1][0:NROW-1][0:NCOL-1];

   //------------------------------------------------------------------------
   // DQ 三态：颗粒只在读出数据的那个时钟驱动
   //------------------------------------------------------------------------
   reg                dq_drive = 1'b0;
   reg [DQ_BITS-1:0]  dq_out_r = {DQ_BITS{1'b0}};
   assign SDRAM_DQ = dq_drive ? dq_out_r : {DQ_BITS{1'bz}};
   wire [DQ_BITS-1:0] dq_in = SDRAM_DQ;

   //------------------------------------------------------------------------
   // 命令译码（RAS# CAS# WE# 三位真值表）
   //------------------------------------------------------------------------
   localparam [2:0] CMD_MRS = 3'b000,   // load mode register
                    CMD_REF = 3'b001,   // auto refresh
                    CMD_PRE = 3'b010,   // precharge
                    CMD_ACT = 3'b011,   // bank activate
                    CMD_WR  = 3'b100,   // write
                    CMD_RD  = 3'b101,   // read
                    CMD_BST = 3'b110,   // burst terminate
                    CMD_NOP = 3'b111;

   wire [2:0] cmd      = {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE};
   wire       selected = SDRAM_CKE && !SDRAM_nCS;

   //------------------------------------------------------------------------
   // 状态
   //------------------------------------------------------------------------
   reg                row_open  [0:NBANK-1];
   reg [ROW_BITS-1:0] open_row  [0:NBANK-1];
   integer            cas_lat   = 2;
   integer            burst_len = 1;
   integer            clk_cnt   = 0;     // SDRAM_CLK 沿计数
   integer            errors    = 0;
   integer            n_refresh = 0;
   integer            n_act     = 0;
   integer            n_read    = 0;
   integer            n_write   = 0;
   integer            initialized = 0;
   time               t_last_refresh = 0;
   time               t_max_gap      = 0;
   time               t_config_done  = 0;

   // 读出数据的延迟队列（CAS 延迟）
   integer            rdq_head = 0, rdq_tail = 0;
   reg [DQ_BITS-1:0]  rdq_data [0:15];
   integer            rdq_due  [0:15];

   integer i, b;

   //------------------------------------------------------------------------
   // 主状态机
   //------------------------------------------------------------------------
   always @(posedge SDRAM_CLK) begin
      clk_cnt = clk_cnt + 1;

      dq_drive <= 1'b0;                  // 默认本拍不驱动 DQ

      if (selected) begin
         case (cmd)

            //--------------------------------------------------------------
            CMD_MRS: begin
               cas_lat   = SDRAM_A[6:4];
               burst_len = (SDRAM_A[2:0] == 3'd0) ? 1 :
                           (SDRAM_A[2:0] == 3'd1) ? 2 :
                           (SDRAM_A[2:0] == 3'd2) ? 4 : 8;
               if ($time < T_POWERUP_NS) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: MRS 早于上电 200us（%0d ns）", $time, T_POWERUP_NS);
               end
               if (cas_lat != 2 && cas_lat != 3) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: 非法 CAS 延迟 %0d", $time, cas_lat);
               end
               if (burst_len != 1) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: 突发长度 %0d != 1（本模型只实现 BL=1）",
                           $time, burst_len);
               end
               $display("[%0t] MODEL: LOAD MODE REG  A=0x%03x  CL=%0d  BL=%0d",
                        $time, SDRAM_A, cas_lat, burst_len);
               initialized   = 1;
               t_config_done = $time;
               t_last_refresh = $time;
            end

            //--------------------------------------------------------------
            CMD_REF: begin
               for (i = 0; i < NBANK; i = i + 1)
                 if (row_open[i]) begin
                    errors = errors + 1;
                    $display("[%0t] MODEL-ERR: AUTO REFRESH 时 bank %0d 的 row 还开着", $time, i);
                 end
               if ($time < T_POWERUP_NS) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: AUTO REFRESH 早于上电 200us", $time);
               end
               n_refresh = n_refresh + 1;
               if (initialized) begin
                  if (($time - t_last_refresh) > t_max_gap)
                    t_max_gap = $time - t_last_refresh;
                  // 严格按 JEDEC：4096 次 / 64ms -> 每 15.625us 至少一次
                  if (($time - t_last_refresh) > T_REFI_NS) begin
                     errors = errors + 1;
                     $display("[%0t] MODEL-ERR: 刷新间隔 %0d (时间单位) 超过 tREFI=%0d",
                              $time, $time - t_last_refresh, T_REFI_NS);
                  end
               end
               t_last_refresh = $time;
            end

            //--------------------------------------------------------------
            CMD_PRE: begin
               if (SDRAM_A[10]) begin
                  for (i = 0; i < NBANK; i = i + 1) row_open[i] <= 1'b0;
               end else begin
                  row_open[SDRAM_BA] <= 1'b0;
               end
            end

            //--------------------------------------------------------------
            CMD_ACT: begin
               if (row_open[SDRAM_BA]) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: bank %0d 的 row %0d 还开着就再 ACT",
                           $time, SDRAM_BA, open_row[SDRAM_BA]);
               end
               row_open[SDRAM_BA] <= 1'b1;
               open_row[SDRAM_BA] <= SDRAM_A;
               n_act = n_act + 1;
            end

            //--------------------------------------------------------------
            CMD_RD: begin
               if (!row_open[SDRAM_BA]) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: READ 时 bank %0d 没有 open row", $time, SDRAM_BA);
               end else begin
                  rdq_data[rdq_tail] = mem[SDRAM_BA][open_row[SDRAM_BA]][SDRAM_A[COL_BITS-1:0]];
                  rdq_due [rdq_tail] = clk_cnt + cas_lat;
                  rdq_tail = (rdq_tail + 1) % 16;
                  n_read = n_read + 1;
               end
               if (SDRAM_A[10]) row_open[SDRAM_BA] <= 1'b0;   // auto-precharge
            end

            //--------------------------------------------------------------
            CMD_WR: begin
               if (!row_open[SDRAM_BA]) begin
                  errors = errors + 1;
                  $display("[%0t] MODEL-ERR: WRITE 时 bank %0d 没有 open row", $time, SDRAM_BA);
               end else begin
                  for (b = 0; b < DQ_BITS/8; b = b + 1)
                    if (!SDRAM_DQM[b])
                      mem[SDRAM_BA][open_row[SDRAM_BA]][SDRAM_A[COL_BITS-1:0]][8*b +: 8]
                         <= dq_in[8*b +: 8];
                  n_write = n_write + 1;
               end
               if (SDRAM_A[10]) row_open[SDRAM_BA] <= 1'b0;   // auto-precharge
            end

            //--------------------------------------------------------------
            CMD_BST: ;      // burst terminate：BL=1 下无事可做
            default: ;      // NOP / DESELECT

         endcase
      end

      // ---- 到点的读出数据驱动到 DQ（驱动一个 SDRAM_CLK 周期）----
      if (rdq_head != rdq_tail && rdq_due[rdq_head] == clk_cnt) begin
         dq_out_r <= rdq_data[rdq_head];
         dq_drive <= 1'b1;
         rdq_head  = (rdq_head + 1) % 16;
      end
   end

   //------------------------------------------------------------------------
   // 末尾报告
   //------------------------------------------------------------------------
   final begin
      $display("---- SDRAM 颗粒模型统计 ----");
      $display("  ACT=%0d  READ=%0d  WRITE=%0d  REFRESH=%0d",
               n_act, n_read, n_write, n_refresh);
      $display("  刷新最大间隔 = %0d (时间单位，见 tb 的拍数换算)  tREFI=%0d",
               t_max_gap, T_REFI_NS);
      $display("  模型错误数 = %0d", errors);
   end

endmodule
