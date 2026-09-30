//=============================================================================
// ram_win_tb.v -- 单独测试 wide_ram + ram_win_adapter
//
// 测试策略（三层，互相独立）
// --------------------------
//   ① wide_ram 单独：字节选通语义（写哪个字节、读回什么）
//   ② 黄金模型：tb 里的字节数组 gold[]，按"窗口语义"手写期望值
//        read  : window = {gold[a+3], gold[a+2], gold[a+1], gold[a]}   (小端)
//        write : be[k]=1 时 gold[a+k] = wdata[8k+7:8k]
//   ③ 对拍旧实现：同一组激励同时打给 ram_win_adapter(新) 和
//        legacy/handshake_bus_ram_64K.v(旧, 字节串行；已移入 legacy)
//        两者是**独立实现**，读回窗口必须逐位相同 —— 这才叫"语义等价"
//
// 覆盖
// ----
//   * 对齐/非对齐(off=0..3) × 字/单字节/多字节使能 × 读/写
//   * 地址扫描：多组基址 × 4 个偏移 × 5 种字节使能
//   * 边界：跨字（非对齐字访问会横跨两个字）
//
// 用法：bash run_ramwin.sh
//=============================================================================
`timescale 1ns/1ps

module ram_win_tb;

   localparam integer NA = 11;                  // 8KB = 2048 字
   localparam integer NW = (1 << NA);

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   integer npass = 0, nfail = 0, nops = 0;
   integer i, k;

   // ---- 黄金模型：字节数组（64K，与旧实现同口径）----
   reg [7:0] gold [0:65535];

   //========================================================================
   // 被测：适配器 + 宽 RAM
   //========================================================================
   reg         vld = 0, we = 0;
   reg [3:0]   ben = 0;
   reg [31:0]  addr = 0, wdat = 0;

   wire        dut_rdy, dut_dn;
   wire [31:0] dut_rd;

   ram_win_adapter #(.AW(NA)) dut (
      .clk(clk), .rst(rst),
      .req_valid(vld), .req_we(we), .req_byte_en(ben),
      .req_addr(addr), .req_wdata(wdat),
      .req_ready(dut_rdy), .req_done(dut_dn), .req_rdata(dut_rd)
   );

   //========================================================================
   // 参考：仓库里现有的字节串行实现（同一组激励）
   //   注意：它的 status 是 negedge 更新且没有复位逻辑，靠 first negedge 的
   //   default 分支回到 st_ready；所以测试要等复位后再开始。
   //========================================================================
   wire        ref_rdy, ref_dn;
   wire [31:0] ref_rd;
   wire [3:0]  ref_status;

   hsb_ram refr (
      .clk(clk), .rst(rst),
      .req_valid(vld), .req_we(we), .req_byte_en(ben),
      .req_addr(addr), .req_wdata(wdat),
      .req_rdata(ref_rd), .req_done(ref_dn), .req_ready(ref_rdy),
      .status(ref_status)
   );

   //========================================================================
   // ① 单独测的 wide_ram
   //========================================================================
   reg          r0_en = 0, r0_we = 0;
   reg [NA-1:0] r0_addr = 0;
   reg [3:0]    r0_strb = 0;
   reg [31:0]   r0_wdat = 0;
   wire [31:0]  r0_rd;

   wide_ram #(.AW(NA)) ram0 (
      .clk(clk), .rst(rst),
      .en(r0_en), .we(r0_we), .addr(r0_addr),
      .strb(r0_strb), .wdata(r0_wdat), .rdata(r0_rd)
   );

   //========================================================================
   // 工具任务
   //========================================================================

   // 采样点：posedge 之后 1ns —— 两边的组合输出都已稳定，
   // 又避开 negedge（旧实现的 status 在 negedge 更新）
   task tick;
      begin
         @(posedge clk); #1;
      end
   endtask

   task chk;
      input             cond;
      input [8*72-1:0]  msg;
      begin
         if (cond) npass = npass + 1;
         else begin
            nfail = nfail + 1;
            $display("  FAIL  %0s", msg);
         end
      end
   endtask

   // wide_ram 单独：写一个字节选通、读回
   task ram0_write;
      input [NA-1:0] a;
      input [3:0]    s;
      input [31:0]   d;
      begin
         @(posedge clk); #1;
         r0_en = 1; r0_we = 1; r0_addr = a; r0_strb = s; r0_wdat = d;
         @(posedge clk); #1;
         r0_en = 0; r0_we = 0; r0_strb = 0;
      end
   endtask

   task ram0_read;
      input [NA-1:0] a;
      output [31:0]  d;
      begin
         @(posedge clk); #1;
         r0_en = 1; r0_we = 0; r0_addr = a;
         @(posedge clk); #1;       // 寄存输出：下一拍数据才有效
         d = r0_rd;
         @(posedge clk); #1;
         r0_en = 0; r0_we = 0;
      end
   endtask

   // 延迟统计（valid -> done，单位拍）
   integer    dut_cyc_tot = 0, ref_cyc_tot = 0, cyc_n = 0;
   // 只统计"对齐整字读" —— 取指走的就是这一档，是算 IPC 收益的关键数字
   integer    al_dut_cyc = 0, al_ref_cyc = 0, al_n = 0;

   // 一笔总线事务：同时打给 DUT 与 REF；写时更新黄金模型，读时三方比对
   task bus_op;
      input [31:0] a;
      input [3:0]  be;
      input        w;
      input [31:0] wd;
      reg [31:0]   exp;
      reg [15:0]   a16;
      integer      kk;
      integer      c_dut, c_ref;
      reg          dn_dut, dn_ref;
      begin
         // ---- 黄金模型 ----
         a16 = a[15:0];
         if (w)
           for (kk = 0; kk < 4; kk = kk + 1)
             if (be[kk]) gold[a16 + kk] = wd[8*kk +: 8];
         exp = { gold[a16 + 3], gold[a16 + 2], gold[a16 + 1], gold[a16 + 0] };

         // ---- 等两边 ready，抬事务 ----
         tick;
         while (!(dut_rdy && ref_rdy)) tick;
         vld = 1'b1; we = w; ben = be; addr = a; wdat = wd;

         // ---- 等两边 done（done 是电平，会保持到撤 valid）；分别记拍 ----
         c_dut = 0; c_ref = 0; dn_dut = 0; dn_ref = 0;
         while (!(dn_dut && dn_ref)) begin
            tick;
            if (!dn_dut) c_dut = c_dut + 1;
            if (!dn_ref) c_ref = c_ref + 1;
            if (dut_dn) dn_dut = 1;
            if (ref_dn) dn_ref = 1;
         end
         dut_cyc_tot = dut_cyc_tot + c_dut;
         ref_cyc_tot = ref_cyc_tot + c_ref;
         cyc_n       = cyc_n + 1;
         if (!w && (be == 4'hF) && (a[1:0] == 2'd0)) begin
            al_dut_cyc = al_dut_cyc + c_dut;
            al_ref_cyc = al_ref_cyc + c_ref;
            al_n       = al_n + 1;
         end

         // ---- 比对：只有读有意义（旧实现在写事务期间 req_rdata 保持 0）----
         if (!w) begin
            nops = nops + 1;
            if (dut_rd === exp && ref_rd === exp) npass = npass + 1;
            else begin
               nfail = nfail + 1;
               $display("  FAIL rd a=0x%08X be=%b  dut=0x%08X ref=0x%08X exp=0x%08X",
                        a, be, dut_rd, ref_rd, exp);
            end
         end

         // ---- 撤 valid，等两边回 ready ----
         vld = 1'b0;
         tick;
         while (!(dut_rdy && ref_rdy)) tick;
      end
   endtask

   //========================================================================
   // 主流程
   //========================================================================
   reg [31:0] rd0, wd;
   integer    off, bi, ci;
   integer    wdcyc = 0;
   reg [3:0]  be_list [0:4];
   reg [31:0] base_list [0:7];

   // 看门狗：协议挂住时不要跑到天荒地老
   always @(posedge clk) begin
      wdcyc = wdcyc + 1;
      if (wdcyc > 200000) begin
         $display("RAMWIN RESULT: FAIL (timeout, %0d 拍)", wdcyc);
         $finish;
      end
   end

   initial begin
      be_list[0] = 4'h1;   // 单字节
      be_list[1] = 4'h2;
      be_list[2] = 4'h4;
      be_list[3] = 4'h8;
      be_list[4] = 4'hF;   // 整字

      base_list[0] = 32'h0000_0200;
      base_list[1] = 32'h0000_0204;
      base_list[2] = 32'h0000_0210;
      base_list[3] = 32'h0000_0300;
      base_list[4] = 32'h0000_0340;
      base_list[5] = 32'h0000_0700;
      base_list[6] = 32'h0000_1000;
      base_list[7] = 32'h0000_1FF0;   // 贴近 8KB 顶端（A/B 两个字都在范围内）

      $display("=== ram_win_tb: wide_ram + ram_win_adapter ===");

      // ---- 清空三方（旧实现内部会 $readmemh /tmp/main.hex，这里覆盖掉）----
      #1;
      for (k = 0; k < 65536; k = k + 1) begin
         gold[k] = 8'h00;
         refr.sram.data[k] = 8'h00;
      end
      for (k = 0; k < NW; k = k + 1) dut.ram.mem[k] = 32'h0;

      #100;
      rst = 0;
      #200;

      //=====================================================================
      $display("--- Phase 1: wide_ram 单独（字节选通语义）---");
      //=====================================================================
      ram0_write(11'd3, 4'hF, 32'hAABBCCDD);
      ram0_read (11'd3, rd0);
      chk(rd0 === 32'hAABBCCDD, "wide_ram 整字写读回");

      ram0_write(11'd3, 4'h2, 32'h00005500);       // 只写 byte1
      ram0_read (11'd3, rd0);
      chk(rd0 === 32'hAABB55DD, "wide_ram strb=0010 只改 byte1");

      ram0_write(11'd3, 4'h8, 32'h11000000);       // 只写 byte3
      ram0_read (11'd3, rd0);
      chk(rd0 === 32'h11BB55DD, "wide_ram strb=1000 只改 byte3");

      ram0_write(11'd3, 4'h0, 32'hFFFFFFFF);       // 不写
      ram0_read (11'd3, rd0);
      chk(rd0 === 32'h11BB55DD, "wide_ram strb=0000 不改动");

      ram0_write(11'd3, 4'h5, 32'h0F0F0F0F);       // byte0+byte2
      ram0_read (11'd3, rd0);
      chk(rd0 === 32'h110F550F, "wide_ram strb=0101 改 byte0/byte2");

      //=====================================================================
      $display("--- Phase 2: 适配器定向用例（与旧实现对拍）---");
      //=====================================================================
      // 对齐整字写 -> 读回窗口
      bus_op(32'h0000_0200, 4'hF, 1'b1, 32'h1122_3344);
      bus_op(32'h0000_0200, 4'hF, 1'b0, 32'h0);

      // 非对齐整字写（跨两个字）-> 读回
      bus_op(32'h0000_0201, 4'hF, 1'b1, 32'hAABB_CCDD);
      bus_op(32'h0000_0201, 4'hF, 1'b0, 32'h0);
      bus_op(32'h0000_0202, 4'hF, 1'b0, 32'h0);
      bus_op(32'h0000_0203, 4'hF, 1'b0, 32'h0);

      // 各偏移的单字节写/读
      for (off = 0; off < 4; off = off + 1) begin
         bus_op(32'h0000_0210 + off, 4'h1, 1'b1, 32'h0000_005A + off);
         bus_op(32'h0000_0210 + off, 4'h1, 1'b0, 32'h0);
         bus_op(32'h0000_0210 + off, 4'hF, 1'b0, 32'h0);
      end

      // 非对齐写 + 非对齐读，交叉验证
      bus_op(32'h0000_0222, 4'hF, 1'b1, 32'hDEAD_BEEF);
      bus_op(32'h0000_0223, 4'h3, 1'b0, 32'h0);
      bus_op(32'h0000_0221, 4'h6, 1'b0, 32'h0);

      //=====================================================================
      $display("--- Phase 3: 地址 × 偏移 × 字节使能 扫描 ---");
      //=====================================================================
      for (bi = 0; bi < 8; bi = bi + 1) begin
         for (off = 0; off < 4; off = off + 1) begin
            for (ci = 0; ci < 5; ci = ci + 1) begin
               wd = (base_list[bi] << 8) | (off << 4) | ci;
               // 写 -> 读回
               bus_op(base_list[bi] + off, be_list[ci], 1'b1, wd);
               bus_op(base_list[bi] + off, be_list[ci], 1'b0, 32'h0);
               // 整字读回（覆盖写进去的窗口）
               bus_op(base_list[bi] + off, 4'hF, 1'b0, 32'h0);
            end
         end
      end

      //=====================================================================
      // 汇总
      //=====================================================================
      $display("");
      $display("=== 汇总 ===");
      $display("  检查项 %0d，其中读事务对拍 %0d 笔", npass + nfail, nops);
      if (cyc_n > 0) begin
         $display("  事务延迟(valid->done)：新适配器 %.2f 拍/笔，旧字节串行 %.2f 拍/笔，加速 %.1f 倍",
                  dut_cyc_tot * 1.0 / cyc_n, ref_cyc_tot * 1.0 / cyc_n,
                  ref_cyc_tot * 1.0 / dut_cyc_tot);
      end
      if (al_n > 0) begin
         $display("  其中对齐整字读(%0d 笔，取指走的就是这档)：新 %.2f 拍，旧 %.2f 拍",
                  al_n, al_dut_cyc * 1.0 / al_n, al_ref_cyc * 1.0 / al_n);
      end
      if (nfail == 0)
        $display("RAMWIN RESULT: PASS (%0d/%0d)", npass, npass + nfail);
      else
        $display("RAMWIN RESULT: FAIL (%0d 项不符, 共 %0d)", nfail, npass + nfail);

      $finish;
   end

endmodule
