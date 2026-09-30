//=============================================================================
// breath_tb.v -- 端到端：C 程序生成波形数组，DMA 把它搬到 GPIO 做呼吸灯
//
//   bash test-instr/autotest/run_breath.sh
//
// 判据不看程序自报，全部从**总线上的客观事实**和**引脚波形**量出来：
//   1. LED0（gpio 引脚）的占空比必须"一路升到顶再一路降回来" —— 这就是呼吸；
//   2. 占空比窗口直接对着 data1 里的波形数组数 1 的个数，两边必须一致
//      （证明"生成的数组"和"看到的亮度"是同一个东西）；
//   3. DMA 主机口上的每一笔写事务都必须打在 GPIO、byte_en=1、数据只有 0/1；
//      每一笔读事务都必须落在 data1 的 256 字节窗口里；
//   4. **全程零违规**：CPU 与 DMA 的每一次所有权交接都不能撞车
//      （PERR 一旦置起就说明交接时序错了）；
//   5. 有卡死兜底：一个窗口迟迟出不来就报 FAIL 并打印总线计数，而不是挂住。
//
// 亮度窗口怎么切
// --------------
//   每一级亮度的流程是"停 DMA（busy=0）-> 重填数组 -> 再启动（busy=1）"，
//   所以 `soc.dma.busy` 的每个**上升沿**就是一级亮度的起点。窗口 = 两个上升沿
//   之间，里面正好是一整段连续 PWM（HOLD 个周期）。用它的 on/总拍数当占空比。
//
// 用 -DHOLD=n 编出短版程序时（run_breath.sh 的 SIM_HOLD），窗口划分完全一样，
// 只是"每级亮度的槽数"变少 —— 判据里的绝对拍数会跟着变，所以这里全部按
// **相对量**（占空比、每窗口写事务数比例）来判，不写死拍数。
//=============================================================================
`timescale 1ns/1ps
module breath_tb;

   //========================================================================
   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;   // 8 位准双向 GPIO

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .usart1_tx(), .usart1_clkout(),
                    .usart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   //========================================================================
   // 与 breath_dma.c 约定的常量（改 C 里的 SLOTS/DUTY_STEP/NLEVELS 要同步）
   //========================================================================
`ifndef TB_SLOTS
`define TB_SLOTS 256
`endif
`ifndef TB_DUTY_STEP
`define TB_DUTY_STEP 4
`endif
// C 里的 HOLD：只用来算"多久没出新窗口就算卡死"，不参与判据
`ifndef TB_HOLD
`define TB_HOLD 125
`endif
   // 这两个必须和编译 C 时传的 -DSLOTS/-DDUTY_STEP 一致（run_breath.sh 两边一起传）
   localparam integer SLOTS     = `TB_SLOTS;
   localparam integer DUTY_STEP = `TB_DUTY_STEP;
   localparam [31:0]  GPIO_ADDR = 32'hFFFF_F800;
   localparam [31:0]  PAT_BASE  = 32'h0000_4000;

   // 一级亮度 = 一个窗口；一轮呼吸 = N 升 + N 降 + 1 次全灭停顿。
   // 再多等一个窗口的起点，好让最后一个窗口的统计完整闭合。
   localparam integer NWIN_UP   = SLOTS / DUTY_STEP - 1;   // 4,8,...,SLOTS-4
   localparam integer NWIN_DOWN = SLOTS / DUTY_STEP - 1;   // 反过来
   localparam integer NWIN      = NWIN_UP + NWIN_DOWN + 1;
   localparam integer NEED      = NWIN + 1;

   // 卡死判据：一级亮度最多也就 (HOLD × SLOTS × 32) 拍（32 拍/槽是极宽松的
   // 上界），再多给 100k 拍给"停机重填 + 启动"用。超了就是真卡住了。
   localparam integer STALL_CYC = `TB_HOLD * SLOTS * 32 + 100000;
   localparam integer TMO_CYC   = 400000000;          // 兜底总上限（约 30 秒）

   //========================================================================
   // 观测点：DMA 的总线主机口 + GPIO 引脚 + 北桥的违规上报
   //========================================================================
   wire        dma_wr = soc.dma.m_req_valid &&  soc.dma.m_req_we;
   wire        dma_rd = soc.dma.m_req_valid && !soc.dma.m_req_we;
   wire [31:0] dma_a  = soc.dma.m_req_addr;
   wire [3:0]  dma_be = soc.dma.m_req_byte_en;
   wire [31:0] dma_d  = soc.dma.m_req_wdata;

   integer nwin = 0;                     // 已开始过的窗口数
   integer last_win_cyc = 0;             // 上一个窗口起点（卡死判据用）
   integer cur_cyc = 0, cur_on = 0;      // 当前窗口的总拍数 / gpio 为高的拍数
   integer cur_busy = 0;                 // 当前窗口里 DMA 真正在跑的拍数
   integer nwr_win = 0;                  // 当前窗口的 DMA 写事务数
   integer nrd_win = 0;
   integer duty  [0:255];                // 每个窗口的占空比（千分之）
   integer pat   [0:255];                // 每个窗口开始时 data1 里 1 的个数
   integer nwr   [0:255];                // 每个窗口的写事务数
   integer busyf [0:255];                // 每个窗口里 DMA 在跑的拍数占比（千分之）

   integer bad_waddr = 0, bad_wbe = 0, bad_wval = 0, bad_raddr = 0;
   integer nperr = 0, nerr = 0, nrise = 0, nfall = 0;
   integer total_cyc = 0;
   integer slot_min = 1000000, slot_max = 0, slot_last = -1;

   reg busy_d = 1'b0, wr_d = 1'b0, gpio_d = 1'b0, perr_d = 1'b0;

   // ---- 数波形数组里有几个 1（直接翻 RAM，不信程序）----
   task count_pat;
      output integer c;
      integer j, b;
      reg [31:0] w;
      begin
         c = 0;
         for (j = 0; j < SLOTS / 4; j = j + 1) begin
            w = soc.d1.ram.mem[j];
            for (b = 0; b < 4; b = b + 1)
               if (w[b*8]) c = c + 1;
         end
      end
   endtask

   //========================================================================
   // 每个时钟沿：量引脚、量总线、切窗口
   //========================================================================
   always @(posedge clk) begin
      cur_cyc   = cur_cyc + 1;
      total_cyc = total_cyc + 1;
      if (gpio) cur_on = cur_on + 1;
      if (soc.dma.busy) cur_busy = cur_busy + 1;

      gpio_d <= gpio;
      if (gpio && !gpio_d) nrise = nrise + 1;
      if (!gpio && gpio_d) nfall = nfall + 1;

      // ---- DMA 写事务 ----
      wr_d <= dma_wr;
      if (dma_wr && !wr_d) begin
         nwr_win = nwr_win + 1;
         if (dma_a  !== GPIO_ADDR) bad_waddr = bad_waddr + 1;
         if (dma_be !== 4'b0001)   bad_wbe   = bad_wbe + 1;
         if (dma_d  !== 32'd0 && dma_d !== 32'd1) bad_wval = bad_wval + 1;
         // 相邻两笔写事务的间隔 = 一个槽的周期（对齐读 1 次/非对齐读 2 次，
         // 所以只差 1 拍，用 min/max 看抖动）
         if (slot_last >= 0) begin
            if (total_cyc - slot_last < slot_min) slot_min = total_cyc - slot_last;
            if (total_cyc - slot_last > slot_max) slot_max = total_cyc - slot_last;
         end
         slot_last = total_cyc;
      end

      // ---- DMA 读事务（源必须是 data1 头部那 256 字节）----
      if (dma_rd && !soc.dma.m_req_we) nrd_win = nrd_win + 1;
      if (dma_rd && (dma_a < PAT_BASE || dma_a >= PAT_BASE + SLOTS))
         bad_raddr = bad_raddr + 1;

      // ---- 违规：北桥的实时上报 + 粘滞寄存器 ----
      perr_d <= soc.nb.perr_set;
      if (soc.nb.perr_set && !perr_d) begin
         nperr = nperr + 1;
         $display("  [viol] t=%0d dev=%0d is_dma=%b is_cpu=%b addr=%h own=%h",
                  total_cyc, soc.nb.perr_dev, soc.nb.perr_is_dma,
                  soc.nb.perr_is_cpu, soc.h1_req_addr, soc.nb.own_lat);
      end
      if (soc.dma.st_err) nerr = nerr + 1;

      // ---- 窗口切分：busy 上升沿 = 一级亮度的起点 ----
      busy_d <= soc.dma.busy;
      if (soc.dma.busy && !busy_d) begin
         if (nwin > 0 && nwin <= 255) begin
            duty[nwin-1] = (cur_on * 1000) / (cur_cyc > 0 ? cur_cyc : 1);
            nwr [nwin-1] = nwr_win;
            busyf[nwin-1] = (cur_busy * 1000) / (cur_cyc > 0 ? cur_cyc : 1);
         end
         if (nwin <= 255) count_pat(pat[nwin]);
         last_win_cyc = total_cyc;
         nwin = nwin + 1;
         cur_cyc = 0; cur_on = 0; cur_busy = 0; nwr_win = 0; nrd_win = 0;
      end
   end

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
            $display("  PASS  %-22s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-22s %0s", nm, note); end
      end
   endtask

   //========================================================================
   reg [8*256-1:0] hexpath;
   integer k, tmo, cbad, cmax, cmaxat, cmin, cminat, nwr_expect, nwr_bad;
   integer first_cyc, last_cyc, breath_cyc, nwin_d = -1;

   reg [31:0] pat_sum;

   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "breath_words.hex";
      #1;
      // block0 只有 16K = 4096 字；程序在低地址，data1-4 由程序自己写
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   //------------------------------------------------------------------------
   initial begin
      $display("=== breath: DMA 呼吸灯端到端（波形数组 -> GPIO）===");
      first_cyc = -1;
      while (nwin < NEED) begin
         @(negedge clk);
         if (nwin >= 1 && first_cyc < 0) first_cyc = total_cyc;
         if (nwin != nwin_d && nwin > 0 && (nwin % 16) == 0) begin
            nwin_d = nwin;
            $display("     ... 亮度窗口 %0d/%0d（t=%0d 拍）", nwin, NEED, total_cyc);
         end
         if (total_cyc - last_win_cyc > STALL_CYC || total_cyc > TMO_CYC) begin
            $display("  !! 卡死：%0d 拍没有新窗口（t=%0d，只切出 %0d/%0d 个窗口）",
                     total_cyc - last_win_cyc, total_cyc, nwin, NEED);
            $display("     一级亮度内的槽数：DMA 写事务 %0d 笔 / 读事务 %0d 笔",
                     nwr_win, nrd_win);
            $display("\nBREATH SUMMARY: %0d PASS, %0d FAIL\nBREATH RESULT: FAIL (timeout)",
                     npass, nfail + 1);
            $finish;
         end
      end
      last_cyc = total_cyc;

      //====================================================================
      $display("-- A. 引脚波形：占空比要真的升上去、再降下来 --");
      //====================================================================
      // 打印一份稀疏曲线，失败时一眼看出卡在哪一级
      for (k = 0; k < NWIN; k = k + 12)
         $display("     窗口 %3d: 数组里 %3d 个 1  实测占空比 %3d.%d%%  写事务 %0d",
                  k, pat[k], duty[k] / 10, duty[k] % 10, nwr[k]);

      cbad = 0; cmax = -1; cmaxat = -1; cmin = 100000; cminat = -1;
      for (k = 0; k < NWIN; k = k + 1) begin
         if (duty[k] > cmax) begin cmax = duty[k]; cmaxat = k; end
         if (duty[k] < cmin) begin cmin = duty[k]; cminat = k; end
      end
      // 峰值判据跟 HOLD 有关：停机重填那点空隙是固定的（约 256 个槽），
      // HOLD 越小它占的比例越大，所以这里只要求"亮到七成以上"，精确的
      // 一致性交给下面 B.match（它把停机空隙一起算进去了）。
      chk("A.peak", cmax > 700, $sformatf("峰值占空比 %0d.%0d%%（窗口 %0d）",
                                          cmax/10, cmax%10, cmaxat));

      // 升段：0..62 单调不减（允许 1‰ 的量化抖动）
      cbad = 0;
      for (k = 1; k < NWIN_UP; k = k + 1)
         if (duty[k] + 1 < duty[k-1]) cbad = cbad + 1;
      chk("A.ramp_up", cbad == 0,
          $sformatf("%0d 个窗口一路上升（4->%0d 槽）", NWIN_UP, SLOTS - DUTY_STEP));

      // 降段：63..125 单调不增
      cbad = 0;
      for (k = NWIN_UP + 1; k < NWIN_UP + NWIN_DOWN; k = k + 1)
         if (duty[k] > duty[k-1] + 1) cbad = cbad + 1;
      chk("A.ramp_down", cbad == 0,
          $sformatf("%0d 个窗口一路下降（%0d->4 槽）", NWIN_DOWN, SLOTS - DUTY_STEP));

      chk("A.dark", duty[NWIN-1] < 20,
          $sformatf("呼吸谷底那一级几乎全灭：占空比 %0d.%0d%%",
                    duty[NWIN-1]/10, duty[NWIN-1]%10));

      //====================================================================
      $display("-- B. 波形数组：亮的比例必须等于数组里 1 的比例 --");
      //====================================================================
      // 期望占空比 = (数组里 1 的个数 / 256) × (DMA 真正在跑的时间 / 一级的总时间)
      // 后者把这个窗口里"停机重填"那段空隙算进去 —— 它随 HOLD 变化，
      // 所以这么写的好处是：**同一套判据在 HOLD=4 和 HOLD=125 下都成立**。
      cbad = 0; cmax = 0;
      for (k = 0; k < NWIN; k = k + 1) begin
         cmax = (pat[k] * busyf[k]) / SLOTS;          // 千分之，期望值
         if (duty[k] < cmax - 25 || duty[k] > cmax + 25) begin
            if (cbad < 4)
               $display("        窗口 %0d: 数组 %0d/256，DMA 在线 %0d‰，期望 %0d‰，实测 %0d‰",
                        k, pat[k], busyf[k], cmax, duty[k]);
            cbad = cbad + 1;
         end
      end
      chk("B.match", cbad == 0,
          $sformatf("%0d 个窗口：引脚占空比 = 数组里 1 的比例 × DMA 在线比例",
                    NWIN));

      // 数组内容本身：应该是 4,8,...,252 再 252,248,...,4，最后 0
      cbad = 0;
      for (k = 0; k < NWIN_UP; k = k + 1)
         if (pat[k] !== (k + 1) * DUTY_STEP) cbad = cbad + 1;
      for (k = 0; k < NWIN_DOWN; k = k + 1)
         if (pat[NWIN_UP + k] !== (NWIN_DOWN - k) * DUTY_STEP) cbad = cbad + 1;
      if (pat[NWIN-1] !== 0) cbad = cbad + 1;
      chk("B.pattern", cbad == 0,
          $sformatf("数组内容 = 4,8,...,%0d / 反过来 / 0（共 %0d 级）", SLOTS - DUTY_STEP, NWIN));

      //====================================================================
      $display("-- C. 总线物证：DMA 每一笔都打在 GPIO 上 --");
      //====================================================================
      chk("C.waddr", bad_waddr == 0,
          $sformatf("所有写事务地址都是 %h（错 %0d 笔）", GPIO_ADDR, bad_waddr));
      chk("C.wbe",   bad_wbe == 0,
          $sformatf("所有写事务 byte_en=0001（错 %0d 笔）", bad_wbe));
      chk("C.wval",  bad_wval == 0,
          $sformatf("所有写事务数据都是 0/1（错 %0d 笔）", bad_wval));
      chk("C.raddr", bad_raddr == 0,
          $sformatf("所有读事务都落在 data1 的 %0d 字节窗口（错 %0d 笔）",
                    SLOTS, bad_raddr));
      $display("      槽周期（相邻两笔写事务的间隔）：min=%0d max=%0d 拍",
               slot_min, slot_max);

      //====================================================================
      $display("-- D. 所有权交接：一次违规都不许有 --");
      //====================================================================
      chk("D.perr", nperr == 0, $sformatf("PERR 全程没置起（%0d 次违规）", nperr));
      chk("D.sticky", soc.bctl.p_valid === 1'b0, "bus_ctrl 的粘滞违规位也是 0");
      chk("D.dmaerr", nerr == 0, $sformatf("DMA 的 STAT.err 全程为 0（%0d 拍看到）", nerr));

      //====================================================================
      $display("-- E. 搬运量：每级亮度的写事务数应该和保持圈数成正比 --");
      //====================================================================
      // 前后两个 PWM 窗口的写事务数应当相等（同一级时长）；全灭那级是 4 倍
      nwr_expect = nwr[1];
      nwr_bad = 0;
      for (k = 1; k < NWIN - 1; k = k + 1)
         if (nwr[k] < nwr_expect * 9 / 10 || nwr[k] > nwr_expect * 11 / 10)
            nwr_bad = nwr_bad + 1;
      chk("E.perwin", nwr_bad == 0,
          $sformatf("每级写事务 %0d 笔（±10%% 内共 %0d 级）", nwr_expect, NWIN - 2));
      chk("E.dark4x", nwr[NWIN-1] > nwr_expect * 3,
          $sformatf("全灭那级是 4 倍时长：%0d 笔 vs %0d 笔", nwr[NWIN-1], nwr_expect));

      //====================================================================
      $display("-- F. 节奏：一轮呼吸的时长 --");
      //====================================================================
      breath_cyc = last_cyc - first_cyc;
      $display("     一轮呼吸（%0d 级）= %0d 拍 = %0d.%03d ms @13.5MHz",
               NWIN, breath_cyc, breath_cyc / 13500, (breath_cyc % 13500) / 13);
      chk("F.pin_toggle", nrise > 1000 && nfall > 1000,
          $sformatf("引脚真的在翻转：%0d 个上升沿 / %0d 个下降沿", nrise, nfall));

      //====================================================================
      $display("");
      if (nfail == 0)
        $display("BREATH SUMMARY: %0d PASS, %0d FAIL\nBREATH RESULT: PASS", npass, nfail);
      else
        $display("BREATH SUMMARY: %0d PASS, %0d FAIL\nBREATH RESULT: FAIL", npass, nfail);
      $finish;
   end

endmodule
