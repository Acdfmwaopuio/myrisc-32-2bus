//=============================================================================
// dma_tb.v -- 【组件测试】DMA 控制器 dma_ctrl 的单元测试
//
//   只例化 dma_ctrl + 一块真内存（wide_ram + ram_win_adapter）+ 一个虚拟 GPIO
//   （真 gpio_reg 一段 1 位引脚 + tb 侧 32 位记录器），**不跑 CPU / 微码 / 汇编**，
//   直接打 dma_ctrl 的 req_* 寄存器口来配置和启动。
//
// 为什么单独测：DMA 的职责是"读一个地址、写一个地址、按步长走、数够次数就停"，
//   和北桥的仲裁/所有权、CPU 微码一点关系都没有。直接驱动它的寄存器口，
//   可以把「启动/完成/中止/违规/循环」「宽度」「步长（含倒序、跨步采样）」
//   「W1C」一条条钉死，不受取指时序干扰，也不用等 P0/P1 的内存图改造。
//
// ── 被测语义（对应 doc/dma-design.md §4.1 / §5.3）────────────────────────
//   一次传输 = 一笔读事务 + 一笔写事务，顺序执行。
//   七个寄存器：SRC / DST / LEN / CTL / STAT / SRC_INC / DST_INC。
//   LEN 是**次数**不是字节数；写 CTL[0]=1 启动、=0 中止；
//   done/err 是 sticky + W1C。
//
// ── 步长是 32 位补码（这是本 tb 后半段的重点）────────────────────────────
//   addr <= addr + INC，最高位为 1 就是往低地址走，不需要方向位。
//     0x0000_0000 固定        -> 打固定外设（TC5 的 GPIO 波形）
//     0x0000_0004 每次 +4     -> 顺序搬字
//     0xFFFF_FFFC 每次 -4     -> 倒序搬字（TC14）
//     0x0000_0003 每次 +3     -> 每 3 字节采样一次（TC15）
//   步长与宽度**互相独立**，所以 width=1 + SRC_INC=3 + DST_INC=1 就是
//   "每 3 字节取 1 字节，写成连续字节流"。
//
// ── 本 tb 的主场景：内存 → 虚拟 GPIO 的波形输出 ──────────────────────────
//   TC5：114 个 4 字节样本从内存搬到固定地址的 GPIO（src 自增、dst 固定），
//   逐笔比对写出去的数据序列 —— 这就是 doc/dma-design.md §0 的判据 A。
//   判据 B（CPU 零停摆）这里测不了：组件级没有 CPU，那是 P3 的事。
//
// ── 用法 ──────────────────────────────────────────────────────────────────
//   bash test-instr/autotest/run_dma.sh
// 或手动（不依赖微码/汇编，任何目录都能跑）：
//   iverilog -g2012 -D sim -I rtl-design -s dma_tb -o /tmp/dma_tb.vvp \
//            rtl-design/dma_ctrl.v rtl-design/wide_ram.v rtl-design/ram_win_adapter.v \
//            rtl-design/gpio_reg.v test-instr/autotest/dma_tb.v
//   vvp /tmp/dma_tb.vvp
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "DMA SUMMARY: <pass> PASS, <fail> FAIL"
//   结论: "DMA RESULT: PASS" / "DMA RESULT: FAIL (...)"
//=============================================================================
`timescale 1ns/1ps

module dma_tb;

   //========================================================================
   // 地址常量（新内存图：RAM0 = 0x0000-0x0FFF，MMIO 槽1 = 0x1000-0x1FFF）
   //   本 tb 不依赖内存图改造，只是借用了这套约定，免得以后改两遍。
   //========================================================================
   localparam [31:0] DMA_BASE  = 32'h0000_1C00;
   localparam [31:0] GPIO_ADDR = 32'h0000_1800;   // gpio_reg 不译码地址，只是选它
   localparam [31:0] R_SRC  = DMA_BASE + 32'h00;
   localparam [31:0] R_DST  = DMA_BASE + 32'h04;
   localparam [31:0] R_LEN  = DMA_BASE + 32'h08;
   localparam [31:0] R_CTL  = DMA_BASE + 32'h0C;
   localparam [31:0] R_STAT = DMA_BASE + 32'h10;
   localparam [31:0] R_SINC = DMA_BASE + 32'h14;
   localparam [31:0] R_DINC = DMA_BASE + 32'h18;

   // CTL 位域（步长不再是 CTL 的位，见 R_SINC / R_DINC）
   localparam [31:0] CTL_EN  = 32'h01;
   localparam [31:0] CTL_IRQ = 32'h02;
   localparam [31:0] CTL_CYC = 32'h04;
   localparam [31:0] CTL_W1  = 32'h0 << 3;   // 1 字节
   localparam [31:0] CTL_W2  = 32'h1 << 3;   // 2 字节
   localparam [31:0] CTL_W4  = 32'h2 << 3;   // 4 字节

   // 步长（32 位补码）
   localparam [31:0] INC_0  = 32'h0000_0000;
   localparam [31:0] INC_P1 = 32'h0000_0001;
   localparam [31:0] INC_P2 = 32'h0000_0002;
   localparam [31:0] INC_P3 = 32'h0000_0003;
   localparam [31:0] INC_P4 = 32'h0000_0004;
   localparam [31:0] INC_N1 = 32'hFFFF_FFFF;   // -1
   localparam [31:0] INC_N4 = 32'hFFFF_FFFC;   // -4

   // 内存字下标（字节地址 >> 2）
   function integer W; input [31:0] a; W = a[11:2]; endfunction

   integer npass = 0, nfail = 0;
   integer i, k, t, bad;
   reg [31:0] got;

   //========================================================================
   // 时钟 / 复位
   //========================================================================
   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   integer cyc = 0;
   always @(posedge clk) cyc = cyc + 1;

   //========================================================================
   // 被测：DMA
   //========================================================================
   reg         cfg_valid = 0, cfg_we = 0;
   reg  [31:0] cfg_addr = 0, cfg_wdata = 0;
   wire [31:0] cfg_rdata;
   wire        cfg_ready, cfg_done;

   wire        m_valid, m_we;
   wire [31:0] m_addr, m_wdata, m_rdata;
   wire [3:0]  m_byte_en;
   wire        m_ready, m_done;

   wire        dma_irq, dma_busy;
   reg         perr_inj = 0;

   dma_ctrl dut (
      .clk(clk), .rst(rst),
      .req_valid(cfg_valid), .req_we(cfg_we),
      .req_addr(cfg_addr), .req_wdata(cfg_wdata),
      .req_rdata(cfg_rdata), .req_ready(cfg_ready), .req_done(cfg_done),
      .m_req_valid(m_valid), .m_req_we(m_we),
      .m_req_addr(m_addr), .m_req_wdata(m_wdata), .m_req_byte_en(m_byte_en),
      .m_req_ready(m_ready), .m_req_done(m_done), .m_req_rdata(m_rdata),
      .irq(dma_irq), .perr(perr_inj), .busy(dma_busy)
   );

   //========================================================================
   // tb 侧的小译码器：把 DMA 的主机口接到两个从机
   //   RAM  : 0x0000-0x0FFF  -> wide_ram + ram_win_adapter（窗口语义，和 soc 里一样）
   //   GPIO : 0x1000-0x1FFF  -> gpio_reg（真设备，8 位准双向）
   //          ⚠ 它是**准双向口**：写 1 = 输出级释放，靠弱上拉给高。tb 里没有
   //            上拉（.cst 对 iverilog 不可见），所以必须显式加 pullup，
   //            否则写 1 的位读到 z —— 那是 tb 缺模型，不是 RTL 的错。
   //========================================================================
   wire mem_sel  = (m_addr[31:16] == 16'h0) && (m_addr[15:12] == 4'h0);
   wire gpio_sel = (m_addr[31:16] == 16'h0) && (m_addr[15:12] != 4'h0);

   wire        mem_ready, mem_done;
   wire [31:0] mem_rdata;
   ram_win_adapter #(.AW(10)) mem (
      .clk(clk), .rst(rst),
      .req_valid(m_valid && mem_sel), .req_we(m_we),
      .req_byte_en(m_byte_en), .req_addr(m_addr), .req_wdata(m_wdata),
      .req_ready(mem_ready), .req_done(mem_done), .req_rdata(m_rdata)
   );

   // ---- 虚拟 GPIO：真设备 + tb 侧 32 位记录器 ----
   wire        gpio_ready, gpio_done;
   wire [31:0] gpio_rdata;
   wire [7:0]  gpio_pin;

   gpio_reg #(.gpio_w(8)) vgpio (
      .clk(clk), .rst(rst),
      .req_valid(m_valid && gpio_sel), .req_we(m_we),
      .req_addr(m_addr), .req_wdata(m_wdata),
      .req_rdata(gpio_rdata), .req_ready(gpio_ready), .req_done(gpio_done),
      .gpio0(gpio_pin)
   );

   // 弱上拉的仿真模型（板上是 .cst 的 PULL_MODE=UP）
   genvar gpu;
   generate
      for (gpu = 0; gpu < 8; gpu = gpu + 1) begin : g_pullup
         pullup pu (gpio_pin[gpu]);
      end
   endgenerate

   assign m_ready = mem_sel ? mem_ready : gpio_ready;
   assign m_done  = mem_sel ? mem_done  : gpio_done;
   assign m_rdata = mem_sel ? mem_rdata : gpio_rdata;

   // ---- 按**字节地址**读内存里的一个字节/半字/字 ----
   //   ⚠ 不能写 mem[W(0x500+i)][7:0]：0x501 和 0x500 是同一个字，
   //     要按 a[1:0] 选字节。宽 RAM 是字数组，适配器给它套的是"窗口语义"，
   //     校验时必须跟着按字节地址取，否则测的是自己的笔误不是 RTL。
   function [7:0] memb;
      input [31:0] a;
      memb = mem.ram.mem[W(a)] >> (8 * a[1:0]);
   endfunction

   function [15:0] memh;
      input [31:0] a;
      memh = mem.ram.mem[W(a)] >> (8 * a[1:0]);
   endfunction

   function [31:0] memw;
      input [31:0] a;
      memw = mem.ram.mem[W(a)];
   endfunction

   // ---- 记录器：GPIO 上出现的每一个写值（这就是"波形"）----
   reg [31:0] glog [0:4095];      // 写出去的数据序列
   integer    gn = 0;             // 笔数
   integer    mtot = 0;           // 主机口完成的事务总数
   integer    bcyc = 0;           // busy 期间经过的拍数（量吞吐用）
   reg [31:0] vgpio32 = 32'h0;    // 最近一次写到 GPIO 的原始 32 位数据（观察用）

   always @(posedge clk) begin
      if (dma_busy) bcyc = bcyc + 1;
      if (m_valid && m_done) mtot = mtot + 1;
      if (m_valid && m_we && gpio_sel) begin
         glog[gn] = m_wdata;
         gn       = gn + 1;
         vgpio32  = m_wdata;
      end
   end

   //========================================================================
   // 寄存器口驱动（negedge 改信号，避开 posedge 竞争）
   //========================================================================
   task bus_wr(input [31:0] a, input [31:0] d);
      begin
         @(negedge clk);
         cfg_valid = 1'b1; cfg_we = 1'b1; cfg_addr = a; cfg_wdata = d;
         @(posedge clk);          // DUT 采样（in_txn=0 -> 写入）
         @(negedge clk);
         cfg_valid = 1'b0;
         @(posedge clk);          // in_txn 落下
      end
   endtask

   task bus_rd(input [31:0] a, output [31:0] d);
      begin
         @(negedge clk);
         cfg_valid = 1'b1; cfg_we = 1'b0; cfg_addr = a;
         #1 d = cfg_rdata;        // req_rdata 是组合回读
         @(posedge clk);
         @(negedge clk);
         cfg_valid = 1'b0;
         @(posedge clk);
      end
   endtask

   // 清场：中止（若在跑）+ 清 done/err + 关中断，并把记录器归零
   task clr_all;
      begin
         perr_inj = 1'b0;
         bus_wr(R_CTL, 32'h0);
         bus_wr(R_STAT, 32'h6);
         bus_wr(R_CTL, 32'h0);
         bus_wr(R_STAT, 32'h6);
         @(negedge clk);
         gn = 0; mtot = 0; bcyc = 0; vgpio32 = 32'h0;
      end
   endtask

   // 配好参数并启动（步长是独立的两个 32 位寄存器）
   task start_xfer(input [31:0] src, input [31:0] dst, input [31:0] len,
                   input [31:0] ctl, input [31:0] sinc, input [31:0] dinc);
      begin
         bus_wr(R_SRC,  src);
         bus_wr(R_DST,  dst);
         bus_wr(R_LEN,  len);
         bus_wr(R_SINC, sinc);
         bus_wr(R_DINC, dinc);
         bus_wr(R_STAT, 32'h6);       // 清上一次的 done/err
         bus_wr(R_CTL, ctl | CTL_EN); // 最后写 CTL = 启动
      end
   endtask

   // 等 busy 抬起再落下（LEN=0 时不抬，也能容忍）
   task wait_done(input integer tmo);
      begin
         t = 0;
         while (!dma_busy && t < 20) begin @(negedge clk); t = t + 1; end
         t = 0;
         while (dma_busy && t < tmo) begin @(negedge clk); t = t + 1; end
         if (dma_busy) $display("  !! 超时：DMA 在 %0d 拍内没结束", tmo);
      end
   endtask

   // 往某个**字节地址**写一个字节（用来铺测试数据）
   task setb(input [31:0] a, input [7:0] v);
      reg [31:0] sh, msk;
      begin
         sh  = {24'b0, v} << (8 * a[1:0]);
         msk = 32'h0000_00FF << (8 * a[1:0]);
         mem.ram.mem[W(a)] = (mem.ram.mem[W(a)] & ~msk) | sh;
      end
   endtask

   task chk(input string nm, input ok, input string note);
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-20s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-20s %0s", nm, note);
         end
      end
   endtask

   //========================================================================
   // 测试序列
   //========================================================================
   reg [31:0] v_src, v_dst, v_len, v_ctl, v_stat, v_sinc, v_dinc;

   initial begin
      $display("=== dma_tb: DMA 控制器组件测试 ===");

      // ---- 内存清零 + 预置波形 ----
      for (k = 0; k < 1024; k = k + 1) mem.ram.mem[k] = 32'h0;
      for (i = 0; i < 114; i = i + 1)
        mem.ram.mem[W(32'h400) + i] = 32'hA000_0000 + i;   // 波形样本
      for (i = 0; i < 16; i = i + 1)
        mem.ram.mem[W(32'h200) + i] = 32'h1122_3300 + i;   // memcpy 源

      #100 rst = 1'b0;
      repeat (4) @(posedge clk);

      //=====================================================================
      // TC1 复位状态
      //=====================================================================
      $display("-- TC1 复位状态 --");
      bus_rd(R_STAT, v_stat);
      chk("reset.busy",  v_stat[0] === 1'b0, "复位后 busy=0");
      chk("reset.done",  v_stat[1] === 1'b0, "复位后 done=0");
      chk("reset.err",   v_stat[2] === 1'b0, "复位后 err=0");
      chk("reset.irq",   dma_irq === 1'b0,   "复位后 irq=0");

      //=====================================================================
      // TC2 寄存器读写 / CTL 位映射
      //=====================================================================
      $display("-- TC2 寄存器读写 --");
      bus_wr(R_SRC,  32'h1234_5678);
      bus_wr(R_DST,  32'h9ABC_DEF0);
      bus_wr(R_LEN,  32'h0000_002A);
      bus_wr(R_SINC, 32'hFFFF_FFFC);      // -4，验证补码原样存得下
      bus_wr(R_DINC, 32'h0000_0003);
      bus_wr(R_CTL,  32'h0E);             // en=0, irq|cyc|W2
      bus_rd(R_SRC,  v_src);
      bus_rd(R_DST,  v_dst);
      bus_rd(R_LEN,  v_len);
      bus_rd(R_SINC, v_sinc);
      bus_rd(R_DINC, v_dinc);
      bus_rd(R_CTL,  v_ctl);
      chk("reg.src",  v_src  === 32'h1234_5678, "SRC 回读");
      chk("reg.dst",  v_dst  === 32'h9ABC_DEF0, "DST 回读");
      chk("reg.len",  v_len  === 32'h0000_002A, "LEN 回读");
      chk("reg.sinc", v_sinc === 32'hFFFF_FFFC, "SRC_INC 存得下 -4（32 位补码）");
      chk("reg.dinc", v_dinc === 32'h0000_0003, "DST_INC 存得下 +3");
      chk("reg.ctl",  v_ctl  === 32'h0E,        "CTL 位映射 [4:0] 原样回读");
      clr_all;

      //=====================================================================
      // TC3 LEN=0：空搬运，不产生任何总线事务
      //=====================================================================
      $display("-- TC3 LEN=0 空搬运 --");
      clr_all;
      start_xfer(32'h0000_0000, GPIO_ADDR, 32'h0, CTL_W4, INC_0, INC_0);
      wait_done(50);
      bus_rd(R_STAT, v_stat);
      chk("len0.done",  v_stat[1] === 1'b1, "LEN=0 立即完成");
      chk("len0.notxn", mtot == 0,          "LEN=0 一笔事务都没发");
      chk("len0.nowr",  gn   == 0,          "GPIO 上没有任何写");

      //=====================================================================
      // TC4 单次传输（src/dst 都固定 = 步长 0）
      //=====================================================================
      $display("-- TC4 单次传输（步长 0 = 固定）--");
      clr_all;
      mem.ram.mem[W(32'h0000)] = 32'hDEAD_BEEF;
      start_xfer(32'h0000_0000, GPIO_ADDR, 32'h1, CTL_W4, INC_0, INC_0);
      wait_done(200);
      bus_rd(R_STAT, v_stat);
      chk("one.done",  v_stat[1] === 1'b1, "完成位置起");
      chk("one.cnt",   gn == 1,            "GPIO 恰好被写 1 次");
      chk("one.val",   gn == 1 && glog[0] === 32'hDEAD_BEEF, "写出去的就是内存里的字");
      chk("one.txn",   mtot == 2,          "共 2 笔事务（1 读 + 1 写）");
      // 样本 0xDEADBEEF 的低 8 位 = 0xEF：ODR 的 bit0=1 -> 释放，靠上拉读到 1；
      // 其余位里写 1 的也都被上拉到 1，写 0 的位被强驱动到 0
      chk("one.pin",   gpio_pin === 8'hEF, "真 gpio_reg 的引脚 = 样本低 8 位（写 1 的位靠上拉）");

      //=====================================================================
      // TC5 【主场景】114 个 4 字节样本 → 虚拟 GPIO，src 自增 / dst 固定
      //=====================================================================
      $display("-- TC5 波形输出 114 样本（src +4 / dst 固定）--");
      clr_all;
      start_xfer(32'h0000_0400, GPIO_ADDR, 32'd114, CTL_W4, INC_P4, INC_0);
      wait_done(5000);
      bus_rd(R_STAT, v_stat);
      chk("wave.done", v_stat[1] === 1'b1, "完成位置起");
      chk("wave.cnt",  gn == 114,          "GPIO 恰好被写 114 次");
      chk("wave.txn",  mtot == 228,        "共 228 笔事务（114 读 + 114 写）");
      bad = 0;
      for (i = 0; i < 114 && i < gn; i = i + 1)
        if (glog[i] !== (32'hA000_0000 + i)) bad = bad + 1;
      chk("wave.seq",  bad == 0, "114 个样本逐笔与内存一致（这就是波形）");
      chk("wave.last", vgpio32 === (32'hA000_0000 + 113), "虚拟引脚停在最后一个样本");
      // 最后一个样本 0xA000_0071：低 8 位 = 0x71。
      // 准双向口下"写 1 的位"是释放 -> 靠 tb 的 pullup 读到 1，"写 0 的位"强低，
      // 所以 8 位真引脚应该**等于样本低 8 位**（不是只等于 bit0）。
      chk("wave.pin",  gpio_pin === ((32'hA000_0000 + 113) & 8'hFF),
                       "真引脚 8 位 = 最后一个样本的低 8 位");
      $display("  NOTE  wave: 114 次传输用了 %0d 拍（%.2f 拍/次）", bcyc, bcyc / 114.0);

      //=====================================================================
      // TC6 memcpy：RAM → RAM，两边都按宽度自增
      //=====================================================================
      $display("-- TC6 memcpy RAM->RAM --");
      clr_all;
      for (i = 0; i < 16; i = i + 1) mem.ram.mem[W(32'h300) + i] = 32'hFFFF_FFFF;
      start_xfer(32'h0000_0200, 32'h0000_0300, 32'd16, CTL_W4, INC_P4, INC_P4);
      wait_done(2000);
      bus_rd(R_STAT, v_stat);
      bad = 0;
      for (i = 0; i < 16; i = i + 1)
        if (mem.ram.mem[W(32'h300) + i] !== (32'h1122_3300 + i)) bad = bad + 1;
      chk("memcpy.done", v_stat[1] === 1'b1, "完成位置起");
      chk("memcpy.data", bad == 0,           "16 个字全部搬对");
      chk("memcpy.txn",  mtot == 32,          "共 32 笔事务");
      chk("memcpy.nogpio", gn == 0,           "全程没碰 GPIO");

      //=====================================================================
      // TC7 / TC8 宽度 1 字节、2 字节
      //=====================================================================
      $display("-- TC7 宽度 1 字节（step +1）--");
      clr_all;
      for (i = 0; i < 8; i = i + 1) mem.ram.mem[W(32'h400) + i] = 32'hA1B2_C3D4;
      for (i = 0; i < 8; i = i + 1) mem.ram.mem[W(32'h500) + i] = 32'h0;
      start_xfer(32'h0000_0400, 32'h0000_0500, 32'd8, CTL_W1, INC_P1, INC_P1);
      wait_done(2000);
      bad = 0;
      for (i = 0; i < 8; i = i + 1)
        if (memb(32'h500 + i) !== memb(32'h400 + i)) bad = bad + 1;
      chk("w1.data", bad == 0, "8 个字节逐字节搬对");

      $display("-- TC8 宽度 2 字节（step +2）--");
      clr_all;
      for (i = 0; i < 8; i = i + 1) mem.ram.mem[W(32'h600) + i] = 32'h5566_7788;
      for (i = 0; i < 8; i = i + 1) mem.ram.mem[W(32'h700) + i] = 32'h0;
      start_xfer(32'h0000_0600, 32'h0000_0700, 32'd8, CTL_W2, INC_P2, INC_P2);
      wait_done(2000);
      bad = 0;
      for (i = 0; i < 8; i = i + 1)
        if (memh(32'h700 + 2*i) !== memh(32'h600 + 2*i)) bad = bad + 1;
      chk("w2.data", bad == 0, "8 个半字逐半字搬对");

      //=====================================================================
      // TC9 非对齐搬字：通用步长下"对齐"没定义，所以不拦；必须正确
      //=====================================================================
      $display("-- TC9 非对齐搬字（不拦，必须正确）--");
      clr_all;
      for (i = 0; i < 16; i = i + 1) setb(32'h401 + i, 8'hA0 + i[7:0]);
      start_xfer(32'h0000_0401, 32'h0000_0501, 32'd4, CTL_W4, INC_P4, INC_P4);
      wait_done(500);
      bus_rd(R_STAT, v_stat);
      bad = 0;
      for (i = 0; i < 16; i = i + 1)
        if (memb(32'h501 + i) !== (8'hA0 + i[7:0])) bad = bad + 1;
      chk("unaln.done", v_stat[1] === 1'b1, "非对齐搬字正常完成");
      chk("unaln.err",  v_stat[2] === 1'b0, "没有报 err（不再拒绝非对齐）");
      chk("unaln.data", bad == 0,           "16 个字节原样搬过去");

      //=====================================================================
      // TC10 违规（perr）：中止 + 报 err_kind=0，不许静默继续
      //=====================================================================
      $display("-- TC10 违规中止 --");
      clr_all;
      start_xfer(32'h0000_0400, GPIO_ADDR, 32'd100000, CTL_W4, INC_P4, INC_0);
      repeat (30) @(negedge clk);
      perr_inj = 1'b1;
      repeat (3) @(negedge clk);
      perr_inj = 1'b0;
      repeat (5) @(negedge clk);
      bus_rd(R_STAT, v_stat);
      chk("perr.stopped", dma_busy === 1'b0, "perr 之后马上停下");
      chk("perr.err",     v_stat[2] === 1'b1, "err 置起");
      chk("perr.kind",    v_stat[3] === 1'b0, "err_kind=0（被总线拒绝）");
      chk("perr.partial", gn < 100000,        "传输没有跑完（确实中止了）");

      //=====================================================================
      // TC11 软件中止：写 CTL=0
      //=====================================================================
      $display("-- TC11 软件中止 --");
      clr_all;
      start_xfer(32'h0000_0400, GPIO_ADDR, 32'd100000, CTL_W4, INC_P4, INC_0);
      repeat (40) @(negedge clk);
      bus_wr(R_CTL, 32'h0);            // en=0 -> 中止
      // ⚠ 基准要在**写完 CTL 并且真的停下之后**取：bus_wr 本身要 3 拍，
      //   这几拍里 DMA 还在正常搬 —— 那不是"没停"，是还没来得及停。
      repeat (20) @(negedge clk);
      k = gn;
      repeat (80) @(negedge clk);      // 再等 80 拍，看它是不是真的冻住了
      bus_rd(R_STAT, v_stat);
      chk("abort.stopped", dma_busy === 1'b0, "写 CTL=0 之后停下");
      chk("abort.frozen",  gn == k,           "停下之后 GPIO 不再有新写");
      chk("abort.nodone",  v_stat[1] === 1'b0, "中止不置 done（软件自己知道）");

      //=====================================================================
      // TC12 cyclic：一轮结束自动重装，跑满两轮以上
      //=====================================================================
      $display("-- TC12 cyclic 循环 --");
      clr_all;
      for (i = 0; i < 4; i = i + 1) mem.ram.mem[W(32'h800) + i] = 32'hC0DE_0000 + i;
      start_xfer(32'h0000_0800, GPIO_ADDR, 32'd4, CTL_W4 | CTL_CYC, INC_P4, INC_0);
      t = 0;
      while (mtot < 16 && t < 2000) begin @(negedge clk); t = t + 1; end
      bus_wr(R_CTL, 32'h0);            // 中止
      bus_rd(R_STAT, v_stat);
      chk("cyc.rounds", mtot >= 16,        "至少跑完两轮（每轮 4 读 + 4 写 = 8 笔）");
      chk("cyc.done",   v_stat[1] === 1'b1, "每轮结束都置 done");
      bad = 0;
      for (i = 0; i < 16 && i < gn; i = i + 1)
        if (glog[i] !== (32'hC0DE_0000 + (i % 4))) bad = bad + 1;
      chk("cyc.data",   bad == 0,           "第二轮重新从 SRC 开头取数");

      //=====================================================================
      // TC13 中断：done + irq_en -> irq；清 done -> irq 落
      //=====================================================================
      $display("-- TC13 中断 --");
      clr_all;
      start_xfer(32'h0000_0000, GPIO_ADDR, 32'd1, CTL_W4 | CTL_IRQ, INC_0, INC_0);
      wait_done(500);
      chk("irq.high", dma_irq === 1'b1, "done && irq_en -> irq 拉高");
      bus_wr(R_STAT, 32'h2);           // W1C done
      @(negedge clk);
      chk("irq.low",  dma_irq === 1'b0, "清 done 之后 irq 落下");
      clr_all;
      start_xfer(32'h0000_0000, GPIO_ADDR, 32'd1, CTL_W4, INC_0, INC_0);
      wait_done(500);
      chk("irq.mask", dma_irq === 1'b0, "irq_en=0 时不给中断");

      //=====================================================================
      // TC14 【步长】倒序搬字：SRC_INC = -4，从高地址往低地址走
      //=====================================================================
      $display("-- TC14 倒序搬字（SRC_INC = 0xFFFF_FFFC）--");
      clr_all;
      for (i = 0; i < 4; i = i + 1) mem.ram.mem[W(32'h900) + i] = 32'hD0 + i;
      for (i = 0; i < 4; i = i + 1) mem.ram.mem[W(32'h980) + i] = 32'h0;
      // SRC 指向**最高**的那个字：第一次读的就是它，然后每次 -4
      start_xfer(32'h0000_090C, 32'h0000_0980, 32'd4, CTL_W4, INC_N4, INC_P4);
      wait_done(500);
      bad = 0;
      for (i = 0; i < 4; i = i + 1)
        if (memw(32'h980 + 4*i) !== (32'hD3 - i)) bad = bad + 1;
      chk("rev-src.data", bad == 0, "源倒着取，目标正着放 -> D3,D2,D1,D0");
      chk("rev-src.rev",  memw(32'h980) === 32'hD3 && memw(32'h98C) === 32'hD0,
                          "首尾确实调过来了");

      //=====================================================================
      // TC15 【步长】每 3 字节采样一次写连续字节流（width=1 + 步长独立）
      //=====================================================================
      $display("-- TC15 每 3 字节采样 -> 字节流（SRC_INC=3, DST_INC=1）--");
      clr_all;
      for (i = 0; i < 24; i = i + 1) setb(32'hA00 + i, 8'h10 + i[7:0]);
      for (i = 0; i < 8; i = i + 1) setb(32'hA80 + i, 8'h00);
      start_xfer(32'h0000_0A00, 32'h0000_0A80, 32'd8, CTL_W1, INC_P3, INC_P1);
      wait_done(500);
      bus_rd(R_STAT, v_stat);
      bad = 0;
      for (i = 0; i < 8; i = i + 1)
        if (memb(32'hA80 + i) !== (8'h10 + 3*i)) bad = bad + 1;
      chk("stride3.done", v_stat[1] === 1'b1, "完成");
      chk("stride3.data", bad == 0,           "目标 = 源的 0,3,6,... 字节，连续写");
      chk("stride3.len",  v_stat[1] === 1'b1 && gn == 0, "目标是内存，没碰 GPIO");

      //=====================================================================
      // TC16 【步长】目标跳写：DST_INC = 2（隔一个字节写一个）
      //=====================================================================
      $display("-- TC16 目标跳写（DST_INC=2）--");
      clr_all;
      for (i = 0; i < 4; i = i + 1) setb(32'hB00 + i, 8'h40 + i[7:0]);
      for (i = 0; i < 8; i = i + 1) setb(32'hB80 + i, 8'hEE);
      start_xfer(32'h0000_0B00, 32'h0000_0B80, 32'd4, CTL_W1, INC_P1, INC_P2);
      wait_done(500);
      bad = 0;
      for (i = 0; i < 4; i = i + 1)
        if (memb(32'hB80 + 2*i) !== (8'h40 + i[7:0])) bad = bad + 1;
      chk("stride2.data", bad == 0,         "只写了 0,2,4,6 四个字节");
      chk("stride2.keep", memb(32'hB81) === 8'hEE && memb(32'hB83) === 8'hEE,
                          "中间的字节没被碰（步长真的生效了）");

      //=====================================================================
      // TC17 【步长】目标倒序：DST_INC = -4
      //=====================================================================
      $display("-- TC17 目标倒序（DST_INC = 0xFFFF_FFFC）--");
      clr_all;
      for (i = 0; i < 4; i = i + 1) mem.ram.mem[W(32'hC00) + i] = 32'hE0 + i;
      for (i = 0; i < 4; i = i + 1) mem.ram.mem[W(32'hC80) + i] = 32'h0;
      start_xfer(32'h0000_0C00, 32'h0000_0C8C, 32'd4, CTL_W4, INC_P4, INC_N4);
      wait_done(500);
      bad = 0;
      for (i = 0; i < 4; i = i + 1)
        if (memw(32'hC80 + 4*i) !== (32'hE3 - i)) bad = bad + 1;
      chk("rev-dst.data", bad == 0, "目标倒着放 -> E3,E2,E1,E0");

      //=====================================================================
      // 汇总
      //=====================================================================
      $display("");
      $display("DMA SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail == 0) $display("DMA RESULT: PASS");
      else            $display("DMA RESULT: FAIL (%0d 项失败)", nfail);
      $finish;
   end

   // 兜底超时：任何情况下不允许仿真挂死
   initial begin
      #20_000_000;
      $display("DMA RESULT: FAIL (全局超时)");
      $finish;
   end

endmodule
