//=============================================================================
// sdram_tb.v -- SDRAM 设备接进 SoC 之后的 CPU 级端到端测试（配合 sdram.asm）
//
// 用法：用同目录 run_sdram.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 被测链路（这条才是"接进 SoC"要验的，不是设备自己那份测试能覆盖的）：
//   CPU → bus_reg_slice?（本 tb 不带）→ 北桥设备 11/12 → sdram_dev → sdram_32b → 颗粒
//
// 独立裁判
// --------
//   期望值**不来自被测设备**，而是：
//     * 写在窗口里的字节 → 直接查**颗粒模型内部阵列**（sdrb），逐字节核对；
//     * 非对齐读的窗口值 → 从颗粒阵列取 A/B 两个字按窗口定义自己拼：
//           window = (A >> 8*off) | (B << (32-8*off))
//   程序（sdram.asm）只负责"写已知值、把读到的原样存回 RAM"，它不算期望值。
//
// 时钟
// ----
//   用 27MHz（37.04ns），与真实板一致 —— 控制器内部那 200us 上电计数是按拍数算的，
//   而颗粒模型的 T_POWERUP_NS 是**按真实时间**判的，两者只有在这个频率下才对得上。
//   其它 autotest 用 #5（10ns）是为了跑得快，这里不能用（模型会报"上电 200us 未到就 MRS"）。
//
// 输出
// ----
//   每条:  "  PASS/FAIL <name> <tag> ..."
//   汇总:  "SDRAM SUMMARY: <pass>/<n> PASS, <fail> FAIL"
//   结论:  "SDRAM RESULT: PASS" / "SDRAM RESULT: FAIL (...)"
//   run_sdram.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module sdram_tb;

   localparam integer N     = 15;          // 检查项数（只用于汇总打印）
   localparam integer MAXC  = 30000;       // 拍上限（37.04ns/拍 ≈ 1.1ms）
   localparam [31:0]  MARK  = 32'h000000AA;

   reg clk = 0;
   reg rst = 1;
   always #18.52 clk = ~clk;               // 27.0MHz

   // ---- 片内 SDRAM 的 55 根颗粒脚 ----
   wire [31:0] IO_sdram_dq;
   wire [10:0] O_sdram_addr;
   wire [1:0]  O_sdram_ba;
   wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_cas_n,
               O_sdram_ras_n, O_sdram_wen_n;
   wire [3:0]  O_sdram_dqm;

   myrisc32_soc soc(
      .clk(clk), .rst(rst),
      .O_sdram_clk(O_sdram_clk),     .O_sdram_cke(O_sdram_cke),
      .O_sdram_cs_n(O_sdram_cs_n),   .O_sdram_cas_n(O_sdram_cas_n),
      .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_wen_n(O_sdram_wen_n),
      .IO_sdram_dq(IO_sdram_dq),     .O_sdram_addr(O_sdram_addr),
      .O_sdram_ba(O_sdram_ba),       .O_sdram_dqm(O_sdram_dqm));

   // 颗粒模型：独立裁判 + 自己检查命令真值表/时序/刷新间隔
   sdr_model #(.T_POWERUP_NS(200000), .T_REFI_NS(15625)) u_sdr(
      .SDRAM_CLK(O_sdram_clk), .SDRAM_CKE(O_sdram_cke), .SDRAM_nCS(O_sdram_cs_n),
      .SDRAM_nRAS(O_sdram_ras_n), .SDRAM_nCAS(O_sdram_cas_n), .SDRAM_nWE(O_sdram_wen_n),
      .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba), .SDRAM_DQM(O_sdram_dqm),
      .SDRAM_DQ(IO_sdram_dq));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer k, cyc, npass, nfail;
   reg [31:0] st;

   // ---- 读 RAM（block0，字数组；0x100..0x13F 是程序放结果的地方）----
   function [31:0] ramw;
      input [31:0] a;
      ramw = soc.mem.ram.mem[a[13:2]];
   endfunction

   // ---- 读**颗粒模型**内部阵列：小端字节 / 对齐字 ----
   function [7:0] sdrb;
      input [22:0] a;
      reg [22:0] wa;
      begin
         wa   = {a[22:2], 2'b00};
         sdrb = u_sdr.mem[wa[22:21]][wa[20:10]][wa[9:2]] >> (8*a[1:0]);
      end
   endfunction

   function [31:0] sdrw;
      input [22:0] a;
      begin
         sdrw = u_sdr.mem[a[22:21]][a[20:10]][a[9:2]];
      end
   endfunction

   // 非对齐读的期望窗口：从颗粒阵列拼出来
   function [31:0] win_exp;
      input [22:0] a;
      begin
         win_exp = (sdrw({a[22:2], 2'b00}) >> {a[1:0], 3'b000})
                 | (sdrw({a[22:2] + 1'b1, 2'b00}) << (6'd32 - {a[1:0], 3'b000}));
      end
   endfunction

   task chk;
      input [8*24-1:0] nm;
      input [31:0]     got;
      input [31:0]     exp;
      input [8*40-1:0] tag;
      begin
         if (got === exp) begin
            npass = npass + 1;
            $display("  PASS  %-12s %-24s got=0x%08X", nm, tag, got);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-12s %-24s got=0x%08X exp=0x%08X", nm, tag, got, exp);
         end
      end
   endtask

   // 逐字节核对"窗口写"（期望：颗粒阵列里 a+k 这个字节 == 值的第 k 字节）
   task chk_wr_bytes;
      input [22:0]     a;
      input [31:0]     v;
      input [8*40-1:0] tag;
      integer b;
      begin
         for (b = 0; b < 4; b = b + 1) begin
            if (sdrb(a + b) === v[8*b +: 8]) begin
               npass = npass + 1;
               $display("  PASS  窗口写       %-22s byte[0x%03X]=0x%02X", tag, a+b, v[8*b +: 8]);
            end else begin
               nfail = nfail + 1;
               $display("  FAIL  窗口写       %-22s byte[0x%03X] got=0x%02X exp=0x%02X",
                        tag, a+b, sdrb(a+b), v[8*b +: 8]);
            end
         end
      end
   endtask

   // ---- 波形导出（只导关键信号）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath)) vcdpath = "sdram.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         sdram_tb.clk, sdram_tb.rst,
         sdram_tb.soc.cu.pc_pointing,
         sdram_tb.soc.cu.req_valid, sdram_tb.soc.cu.req_we,
         sdram_tb.soc.cu.req_addr, sdram_tb.soc.cu.req_wdata,
         sdram_tb.soc.cu.req_byte_en, sdram_tb.soc.cu.req_ready, sdram_tb.soc.cu.req_done,
         // 北桥 → 设备 11/12
         sdram_tb.soc.sd_valid, sdram_tb.soc.sd_ready, sdram_tb.soc.sd_done,
         sdram_tb.soc.sd_addr, sdram_tb.soc.sd_byte_en, sdram_tb.soc.sd_rdata,
         sdram_tb.soc.sdc_valid, sdram_tb.soc.sdc_addr,
         // 设备内部三层 + 控制器
         sdram_tb.soc.sdram.u_win.state,
         sdram_tb.soc.sdram.u_data.status_r,
         sdram_tb.soc.sdram.u_ctrl.state, sdram_tb.soc.sdram.u_ctrl.cycle);
   end

   // ---- 预装程序：清零 block0（4096 字），再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "sdram.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0; nfail = 0; cyc = 0;
      $display("=== sdram: SDRAM 设备（北桥设备 11/12）CPU 级端到端测试 ===");
      $display("    镜像 %0s；时钟 27.0MHz（37.04ns）；期望值来自颗粒模型内部阵列", hexpath);

      wait (rst == 0);
      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (未在 %0d 拍内出现 marker 0xAA —— 极可能停在 SDRAM 的 ready 握手上)", MAXC);
         $display("SDRAM SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("SDRAM RESULT: FAIL (timeout waiting marker)");
         $finish;
      end
      $display("    marker 出现在第 %0d 拍（含 SDRAM 上电 200us ≈ 5415 拍的等 ready）", cyc);

      // (1) 对齐往返：程序写的 0x0111/0x0222/0x0333/0x0444 读回
      chk("aligned lw", ramw(32'h100), 32'h0000_0111, "window 0x00 roundtrip");
      chk("aligned lw", ramw(32'h104), 32'h0000_0222, "window 0x04 roundtrip");
      chk("aligned lw", ramw(32'h108), 32'h0000_0333, "window 0x08 roundtrip");
      chk("aligned lw", ramw(32'h10C), 32'h0000_0444, "window 0x0C roundtrip");

      // (2) 非对齐写：**逐字节**核对颗粒阵列（这才抓得住"拆字拆错"）
      $display("  -- 非对齐写（sw 到 off=1/2/3，逐字节核对颗粒阵列）--");
      chk_wr_bytes(23'h000011, 32'h0000_0A1B, "unaligned sw off1");
      chk_wr_bytes(23'h000016, 32'h0000_0C2D, "unaligned sw off2");
      chk_wr_bytes(23'h00001B, 32'h0000_0E3F, "unaligned sw off3");

      // (3) 非对齐读：期望值按窗口定义从颗粒阵列拼
      $display("  -- 非对齐读（期望值 = 颗粒阵列两个字拼出的窗口）--");
      chk("unaligned lw", ramw(32'h110), win_exp(23'h000011), "lw off1 window");
      chk("unaligned lw", ramw(32'h114), win_exp(23'h000016), "lw off2 window");
      chk("unaligned lb", ramw(32'h118), {24'h0, sdrb(23'h000011)}, "lb off1 byte");

      // (4) 非对齐单字节写：只动那一个字节
      chk("unaligned sb", ramw(32'h11C), 32'h0000_0005, "sb then lb @0x09");
      chk("unaligned sb", ramw(32'h120), sdrw(23'h000008), "word holding sb byte");
      chk("model sb",     {24'h0, sdrb(23'h000009)}, 32'h0000_0005, "model byte @0x09");

      // (5) 配置口（设备 12）
      chk("cfg", ramw(32'h124), 32'd384, "cfg +0x00 REF_PERIOD");
      //     ⚠ STATUS 是**活寄存器**：自动刷新可能正好在这一次读的中间
      //       （state=REFRESH / busy=1 / refresh_active=1）—— 那是**正常行为**，
      //       所以查的是不变量而不是某个固定值：
      //         * init_done 必须为 1（走到这里初始化早过了）
      //         * refresh_active=1 ⇒ state=REFRESH(5) 且 busy=1
      //         * refresh_active=0 ⇒ state=IDLE(2)    且 busy=0
      st = ramw(32'h128);
      chk("cfg", {31'h0, st[1]}, 32'h1, "cfg STATUS init_done");
      chk("cfg", {31'h0, ((st[4] && (st[7:5] == 3'd5) && st[0]) ||
                          (!st[4] && (st[7:5] == 3'd2) && !st[0]))},
                 32'h1, "cfg STATUS state_busy agree");

      // (6) 邻居没被踩
      chk("ram", ramw(32'h12C), 32'h0000_0077, "block0 @0x200 roundtrip");
      chk("mmio",      ramw(32'h130), 32'h0000_005A, "gpio ODR 8bit @0xF800");

      // (7) 颗粒模型自己的检查（命令真值表 / 时序 / 刷新间隔）
      if (u_sdr.errors === 0) begin
         npass = npass + 1;
         $display("  PASS  颗粒模型     errors=0（真值表/时序/tREFI 全过）");
      end else begin
         nfail = nfail + 1;
         $display("  FAIL  颗粒模型     errors=%0d", u_sdr.errors);
      end
      $display("    (颗粒侧统计: ACT=%0d READ=%0d WRITE=%0d REFRESH=%0d)",
               u_sdr.n_act, u_sdr.n_read, u_sdr.n_write, u_sdr.n_refresh);

      $display("SDRAM SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail == 0)
        $display("SDRAM RESULT: PASS");
      else
        $display("SDRAM RESULT: FAIL (%0d 条不符)", nfail);
      $finish;
   end

endmodule
