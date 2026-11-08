//=============================================================================
// dbg-tb.v —— 硬件调试模块（dbg_top）的仿真自查
//
// 给 myrisc32_soc(-D DBG) 配一个"主机模型"：一个独立的 UART 收发器接在
// dbg_rx / dbg_tx 上，位周期与 DUT 一致。于是不必上板就能验证整条路：
//
//   A. PING                       链路通不通、帧格式/字节序对不对
//   B. 没停机时不许碰总线          LB/SB 在 debug_stop=0 时必须回 ST_NOT_HALT
//   C. HALT 真的停住               cpu_clk 的上升沿计数在停机期间不许变
//   D. SB + LB + byte_en 隔离      写 0x25，0x24/0x26/0x27 必须还是 0
//   E. 越界地址要报错              北桥对未译码地址是"静默成功"，得 DM 自己查
//   F. 帧内超时 + 重同步           发半帧就不发了，之后一帧必须仍能被正确解析
//   G. sum 校验错                  故意坏 sum -> SUM_ERR，且下一帧仍能解析
//   H. BURST_W 下载 + 校验         字节数与 16 位累加和要和主机侧算的一致
//   I. RESUME 真的放开             计数恢复增长
//   J. RESET 后 CPU 跑下载的程序    把 gpio_blink.s 前 4 条指令下载进去，
//                                  RESET 之后 gpio 必须在若干拍内变 1
//   V. 调试控制台（P3.5）          下载一支用 CSR 15 打字的程序，RESET 之后用
//                                  0x04 CON 逐字符收回；并验"不守 ready 连写"
//                                  时只留最后一个、丢弃计数 +2
//
// 关于 RAM 初值
// -------------
//   旧 virt_sram 的 $readmemh("/tmp/main.hex") 会让"上电就有程序"，那样 J 项
//   （下载之后才跑起来）就验不出东西了。现在的 wide_ram 只在 -D RAM_INIT 时
//   载入镜像（本目标不带），所以本 tb 自己**直接把 RAM 清零**（层次写）——
//   就算将来加上 -D sim 的自动清零，这里也照样对：CPU 复位后执行的全 0 字是
//   取指公操作，gpio 一直是 0 —— 于是"gpio 变 1"只可能来自刚下载进去的那几条指令。
//
// 运行（或直接 make dbg-sim）
// --------------------------
//   tools/assembler/bin/myrisc32-none-abi-as -i tops/blinky/gpio_blink.s \
//        -o /tmp/dbg_program.hex -f hex
//   iverilog -D DBG -D test -I rtl-design -s dbg_tb -o /tmp/dbg_tb.vvp \
//        <rtl_srcs + sim_dev_srcs + dbg_srcs> tbs/dbg-tb.v
//   （dbg_srcs = tops/dbg/dbg_top.v + devices/std-uart/*，见 Makefile：
//     DM 自成一套放在 tops/dbg/ 下，不进公共 rtl_srcs）
//   cd <仓库根> && vvp /tmp/dbg_tb.vvp
//   （vvp 必须从仓库根跑：镜像用绝对路径 /tmp/dbg_program.hex，
//     而 mcode_ctrl_v2 用的是相对路径 ./data/*.hex）
//=============================================================================
`timescale 1ns/1ps
module dbg_tb;

   // DUT 的位周期 = RELOAD+1 个 clk。取 63 而不是上板的 116，是为了跑得快；
   // 仍远大于一笔总线事务（约 10 拍），不会撞上"收发期间到达的字节被丢掉"。
   localparam [15:0] RELOAD = 16'd63;
   localparam        BIT    = RELOAD + 1;

   localparam [7:0]  ST_OK       = 8'h00,
                     ST_SUM_ERR  = 8'h01,
                     ST_BAD_ADDR = 8'h04,
                     ST_NOT_HALT = 8'h05,
                     ST_OWN      = 8'h06;

   localparam [31:0] PING_MAGIC  = 32'h0011_4514;

   // gpio_blink.s 的前 4 条指令（lui / addi / addi / sw）足以让 gpio 变 1；
   // 后面的延时循环不下载 —— PC 走到 0x10 会落进全 0 的取指循环，gpio 保持在 1。
   localparam [31:0] PLEN = 32'd16;
   // P3 新增命令的状态码 / 事件帧
   localparam [7:0]  ST_RDONLY   = 8'h07;
   localparam [7:0]  ST_EVT      = 8'h80;
   // 停机原因（status_word[15:8]）
   localparam [7:0]  R_HOST_HALT = 8'd1;
   localparam [7:0]  R_BP_PC     = 8'd2;
   localparam [7:0]  R_WP_WRITE  = 8'd3;
   localparam [7:0]  R_STEP_DONE = 8'd5;
   localparam [7:0]  R_RUN_TMO   = 8'd7;
   localparam [7:0]  R_ABORT     = 8'd8;

   reg  clk = 0;
   always #5 clk = ~clk;             // 自由运行时钟（自由时钟域，不门控）

   reg  rst     = 1;
   reg  host_tx = 1;                 // 主机 -> DUT.dbg_rx
   wire dut_tx;                      // DUT.dbg_tx -> 主机
   wire [7:0] gpio;   // 8 位准双向 GPIO

   // 8 位准双向 GPIO 的**弱上拉模型**：板上它来自 .cst 的 PULL_MODE=UP，
   // 而 .cst 对 iverilog 完全不可见 —— 不在这里 pullup，写 1（输出级释放）
   // 的位会读到 z，和板上读到的 1 不一致，就会去追一个不存在的 bug。
   genvar gpu;
   generate
      for (gpu = 0; gpu < 8; gpu = gpu + 1) begin : g_pullup
         pullup pu (gpio[gpu]);
      end
   endgenerate

   myrisc32_soc #(.dbg_reload(RELOAD)) soc
     (
      .clk(clk), .rst(rst),
      // 本测试只用 GPIO 观察 CPU 是否真的跑起来，片上 usart 不打开
      .uart1_tx(),
      .uart1_rx(1'b1),
      .exti(5'b0), .gpio(gpio),
      .dbg_rx(host_tx), .dbg_tx(dut_tx)
      );

   // CPU 走拍计数：直接观察"CPU 到底有没有在走"。
   // P3 之后没有 cpu_clk 了 —— 停机靠 `cpu_ce=0`，所以这里数"ce 为 1 的 clk 拍"。
   // 停机期间不该涨（唯一的例外是调试写寄存器/改 PC 那一拍，测试里会避开）。
   reg [31:0] cpu_edges = 0;
   always@(posedge clk) if (soc.cpu_ce) cpu_edges <= cpu_edges + 32'd1;

   //--------------------------------------------------------------------------
   // 主机侧 UART 发送：起始位 + 8 位数据（LSB 先）+ 停止位
   //--------------------------------------------------------------------------
   task host_send(input [7:0] b);
      integer i;
      begin
         host_tx = 1'b0;  repeat(BIT) @(posedge clk);
         for (i = 0; i < 8; i = i + 1) begin
            host_tx = b[i];
            repeat(BIT) @(posedge clk);
         end
         host_tx = 1'b1;  repeat(BIT) @(posedge clk);
      end
   endtask

   //--------------------------------------------------------------------------
   // 主机侧 UART 接收：等起始位下降沿 -> 半位对齐 -> 位中央采样 -> 查停止位
   //--------------------------------------------------------------------------
   task host_recv(output [7:0] b, output ok);
      integer i, n;
      begin
         b = 8'hxx;  ok = 1'b1;  n = 0;
         while (dut_tx !== 1'b0 && n < 40*BIT) begin @(posedge clk); n = n + 1; end
         if (dut_tx !== 1'b0) ok = 1'b0;
         else begin
            repeat(BIT/2) @(posedge clk);
            if (dut_tx !== 1'b0) ok = 1'b0;
            for (i = 0; i < 8; i = i + 1) begin
               repeat(BIT) @(posedge clk);
               b[i] = dut_tx;
            end
            repeat(BIT) @(posedge clk);
            if (dut_tx !== 1'b1) ok = 1'b0;
         end
      end
   endtask

   //--------------------------------------------------------------------------
   // 主机侧组帧发送：op(1) | addr(4,LE) | data(4,LE) | sum(1)
   //--------------------------------------------------------------------------
   task send_frame(input [7:0] op, input [31:0] addr, input [31:0] data, input bad);
      reg [7:0] s;
      begin
         s = op
           + addr[7:0] + addr[15:8] + addr[23:16] + addr[31:24]
           + data[7:0] + data[15:8] + data[23:16] + data[31:24];
         if (bad) s = s + 8'h5A;
         host_send(op);
         host_send(addr[7:0]);   host_send(addr[15:8]);
         host_send(addr[23:16]); host_send(addr[31:24]);
         host_send(data[7:0]);   host_send(data[15:8]);
         host_send(data[23:16]); host_send(data[31:24]);
         host_send(s);
      end
   endtask

   //--------------------------------------------------------------------------
   // 主机侧收响应：status(1) | data(4,LE) | sum(1)，顺便校验响应的 sum
   //--------------------------------------------------------------------------
   task recv_resp(output [7:0] st, output [31:0] data, output ok);
      reg [7:0] b0, b1, b2, b3, b4, b5, s;
      reg       okb;
      begin
         ok = 1'b1;
         host_recv(b0, okb); if (!okb) ok = 1'b0;
         host_recv(b1, okb); if (!okb) ok = 1'b0;
         host_recv(b2, okb); if (!okb) ok = 1'b0;
         host_recv(b3, okb); if (!okb) ok = 1'b0;
         host_recv(b4, okb); if (!okb) ok = 1'b0;
         host_recv(b5, okb); if (!okb) ok = 1'b0;
         st   = b0;
         data = {b4, b3, b2, b1};
         s    = b0 + b1 + b2 + b3 + b4;
         if (s !== b5) ok = 1'b0;
      end
   endtask

   //--------------------------------------------------------------------------
   // 响应之后线上必须是空闲（高）。
   // 专抓"多发/少发一个字节"：曾经因为 tx_start 不是严格单拍脉冲，发送器发完
   // 回到空闲时 start 还是高的，于是把同一个字节又发了一遍。
   //--------------------------------------------------------------------------
   task expect_idle(output ok);
      integer n;
      begin
         ok = 1'b1;  n = 0;
         while (n < 20*BIT) begin
            @(posedge clk);
            if (dut_tx !== 1'b1) ok = 1'b0;
            n = n + 1;
         end
      end
   endtask

   //--------------------------------------------------------------------------
   // 一笔完整的"请求 -> 响应"，并比对 status/data
   //--------------------------------------------------------------------------
   integer errors = 0;

   task cmd(input [7:0] op, input [31:0] addr, input [31:0] data,
            input [7:0] est, input [31:0] edata, input integer id);
      reg [7:0]  st;
      reg [31:0] d;
      reg        ok;
      begin
         send_frame(op, addr, data, 1'b0);
         recv_resp(st, d, ok);
         if (!ok) begin
            $display("FAIL[%0d] 响应帧没收到 / 响应 sum 不对", id);
            errors = errors + 1;
         end else if (st !== est || d !== edata) begin
            $display("FAIL[%0d] op=%02x status=%02x(期望 %02x) data=%08x(期望 %08x)",
                     id, op, st, est, d, edata);
            errors = errors + 1;
         end else
            $display("ok  [%0d] op=%02x status=%02x data=%08x", id, op, st, d);
      end
   endtask

   task chk32(input [31:0] got, input [31:0] exp, input integer id);
      begin
         if (got !== exp) begin
            $display("FAIL[%0d] got=%08x exp=%08x", id, got, exp);
            errors = errors + 1;
         end else
            $display("ok  [%0d] %08x", id, got);
      end
   endtask

   //--------------------------------------------------------------------------
   // 主流程
   //--------------------------------------------------------------------------
   reg [7:0]  prog [0:63];
   reg [7:0]  cprog [0:127];     // 调试控制台测试程序（P3.5，64 字节）
   reg [7:0]  con_got [0:7];     // 从 0x04 CON 收到的字符
   reg        con_pend, con_ok;  // 当前 CON 响应的 pending / 帧是否完好
   reg [7:0]  con_ch;            // 当前 CON 响应里的字符
   reg [15:0] con_drop;          // 当前 CON 响应里的丢弃计数
   reg [15:0] bsum;
   reg [31:0] e0;
   reg [7:0]  st, rb;
   reg [31:0] d, rw;
   reg        ok, ok2;
   reg [7:0]  rsum2;
   integer    k, n, bi, nfail, clen, nchar, ntry;
   reg [31:0] ref [0:15];

   //--------------------------------------------------------------------------
   // 调试控制台（P3.5）的一笔传输：请求 0x04 CON，响应
   //   data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}
   //   ⚠ 它是**读清**的（非幂等）：pending=1 时这一次就把字符取走了。
   //--------------------------------------------------------------------------
   task con_read(output pend, output [7:0] ch, output [15:0] drop, output ok);
      reg [7:0]  cst;
      reg [31:0] cd;
      begin
         send_frame(8'h04, 32'h0, 32'h0, 1'b0);
         recv_resp(cst, cd, ok);
         if (cst !== ST_OK) ok = 1'b0;
         pend = cd[8];
         ch   = cd[7:0];
         drop = cd[31:16];
      end
   endtask

   initial begin
      $display("=== dbg_tb: 硬件调试模块仿真自查 ===");

      $readmemh("/tmp/dbg_program.hex", prog, 0, 63);
      if (^prog[0] === 1'bx) begin
         $display("FAIL: /tmp/dbg_program.hex 没加载成功（先跑汇编那一步，见文件头）");
         errors = errors + 1;
      end

      // 控制台测试程序（程序 + dbg_con.s 链接产物）。长度 = 第一个 x 之前。
      $readmemh("/tmp/dbg_con_prog.hex", cprog, 0, 127);
      clen = 128;
      for (k = 0; k < 128; k = k + 1)
         if ((clen == 128) && (^cprog[k] === 1'bx)) clen = k;
      if (clen == 0 || clen == 128) begin
         $display("FAIL: /tmp/dbg_con_prog.hex 没加载成功（见 Makefile 的 dbg_con_hex 规则）");
         errors = errors + 1;
      end else
         $display("  (控制台测试镜像 %0d 字节)", clen);

      // 复位期间把 RAM 清零：让"上电就有程序"这件事不存在（见文件头）
      #200;
      for (k = 0; k < 256; k = k + 1) soc.mem.ram.mem[k] = 32'h0;
      rst = 0;
      repeat(20) @(posedge clk);

      //---- A. 链路 ------------------------------------------------------------------
      cmd(8'h00, 32'h0, 32'h0, ST_OK, PING_MAGIC, 0);

      //---- B. 没停机就不许碰总线 ----------------------------------------------------
      cmd(8'h10, 32'h0000_0020, 32'h0,         ST_NOT_HALT, 32'h0, 1);
      cmd(8'h20, 32'h0000_0020, 32'h0000_00A5, ST_NOT_HALT, 32'h0, 2);

      //---- C. HALT -----------------------------------------------------------------
      cmd(8'h30, 32'h0, 32'h0, ST_OK, 32'h0, 3);
      repeat(50) @(posedge clk);

      // 停机后 cpu_clk 不该再有上升沿
      e0 = cpu_edges;
      repeat(500) @(posedge clk);
      chk32(cpu_edges, e0, 4);

      //---- D. 字节读写 + byte_en 隔离 ------------------------------------------------
      cmd(8'h20, 32'h0000_0025, 32'h0000_0077, ST_OK, 32'h0000_0077, 5);
      cmd(8'h10, 32'h0000_0025, 32'h0,         ST_OK, 32'h0000_0077, 6);
      cmd(8'h10, 32'h0000_0024, 32'h0,         ST_OK, 32'h0000_0000, 7);
      cmd(8'h10, 32'h0000_0026, 32'h0,         ST_OK, 32'h0000_0000, 8);
      cmd(8'h10, 32'h0000_0027, 32'h0,         ST_OK, 32'h0000_0000, 9);

      //---- E. 越界地址 --------------------------------------------------------------
      cmd(8'h20, 32'h0001_0000, 32'h0000_0055, ST_BAD_ADDR, 32'h0, 10);

      //---- F. 帧内超时 + 重同步 ------------------------------------------------------
      // 只发 3 个字节就不发了。DM 必须在超时内把半截帧丢掉，否则这 3 个字节会被
      // 吸进下面一帧、拼出一个假帧。等 2000 拍 ≫ 16 个位周期(16*64=1024 拍)。
      host_send(8'h20); host_send(8'h01); host_send(8'h02);
      repeat(2000) @(posedge clk);
      cmd(8'h00, 32'h0, 32'h0, ST_OK, PING_MAGIC, 11);

      //---- G. 坏 sum ----------------------------------------------------------------
      send_frame(8'h00, 32'h0, 32'h0, 1'b1);
      recv_resp(st, d, ok);
      chk32({24'h0, st}, 32'h0000_0001, 12);
      cmd(8'h00, 32'h0, 32'h0, ST_OK, PING_MAGIC, 13);

      //---- H. 下载之前，CPU 跑的是全 0 的取指循环，gpio 必须是 0 ----------------------
      // 这一条是给下面"下载完 gpio 才变 1"做对照的：没有它，"gpio=1"可能来自别处。
      chk32({31'h0, gpio}, 32'h0, 14);

      //---- I. BURST_W 下载 ----------------------------------------------------------
      bsum = 16'h0;
      send_frame(8'h40, 32'h0, PLEN, 1'b0);
      for (k = 0; k < PLEN; k = k + 1) begin
         host_send(prog[k]);
         bsum = bsum + {8'h0, prog[k]};
      end
      recv_resp(st, d, ok);
      if (!ok) begin
         $display("FAIL[15] 下载响应帧没收到 / sum 不对");
         errors = errors + 1;
      end else begin
         chk32({24'h0, st}, 32'h0000_0000, 15);
         chk32({16'h0, d[15:0]},  {16'h0, bsum}, 16);   // 字节累加和
         chk32({16'h0, d[31:16]}, PLEN,          17);   // 字节数
         expect_idle(ok);
         if (!ok) begin
            $display("FAIL[18] 响应之后线上不是空闲（多发/少发了字节）");
            errors = errors + 1;
         end else
            $display("ok  [18] 响应之后线上空闲");
      end

      // 逐字节回读整个镜像
      for (k = 0; k < PLEN; k = k + 1)
         cmd(8'h10, k, 32'h0, ST_OK, {24'h0, prog[k]}, 19 + k);

      //---- J. RESUME：时钟放开 --------------------------------------------------------
      e0 = cpu_edges;
      cmd(8'h31, 32'h0, 32'h0, ST_OK, 32'h0, 35);
      repeat(200) @(posedge clk);
      if (cpu_edges <= e0) begin
         $display("FAIL[36] RESUME 之后 cpu_clk 还是没有沿（n=%0d）", cpu_edges - e0);
         errors = errors + 1;
      end else
         $display("ok  [36] RESUME 之后 CPU 恢复走了 %0d 拍", cpu_edges - e0);

      //---- K. RESET：从 PC=0 跑刚下载的程序 --------------------------------------------
      // 注意必须 RESET 而不是 RESUME：停时钟保留的是"停机那一刻的 PC"，
      // 原地继续只会接着跑老的取指循环，不会去执行刚下载的镜像。
      cmd(8'h32, 32'h0, 32'h0, ST_OK, 32'h0, 37);
      n = 0;
      while (gpio !== 1'b1 && n < 2000) begin
         repeat(10) @(posedge clk);
         n = n + 1;
      end
      if (gpio !== 1'b1) begin
         $display("FAIL[38] RESET 之后 gpio 没变 1：下载的程序没跑起来");
         errors = errors + 1;
      end else
         $display("ok  [38] RESET 之后 gpio 变 1（RESET 后约 %0d 拍内）", n*10);

      //---- L. MMIO：内存和 IO 平等 --------------------------------------------------
      // 这一段验的是"DM 不再自己拿一个地址上界去猜什么是已分配"：能访问什么由
      // 北桥的译码表当场决定。K 段之后 CPU 在跑，先停住。
      cmd(8'h30, 32'h0, 32'h0, ST_OK, 32'h0, 39);

      // 写 GPIO 的 ODR —— 这是**真的外设寄存器**，不是 RAM。
      // 改之前这一笔会被 DM 自己那句 `cmd_addr >= RAM_LIMIT` 挡掉、回 BAD_ADDR。
      cmd(8'h20, 32'hFFFF_F800, 32'h0000_0055, ST_OK, 32'h0000_0055, 40);
      chk32({24'h0, soc.gpio_odr}, 32'h0000_0055, 41);   // 外设状态真的被改了
      cmd(8'h10, 32'hFFFF_F800, 32'h0, ST_OK, 32'h0000_0055, 42);   // 再读回来

      // 另一个 MMIO 设备：bus_ctrl_reg 的 OWN，复位值 0。
      // 要点是它必须回 **OK**（而不是 BAD_ADDR）—— "译码到了、只是值是 0" 和
      // "这个地址根本不存在" 在改之前是分不开的，那正是这次改动的意义。
      cmd(8'h10, 32'hFFFF_FC20, 32'h0, ST_OK, 32'h0000_0000, 43);

      // 未分配的地址仍然必须拒绝（换了一条判据，结论不变）：
      //   2026-10-17 data1-4 加深到 8K 后 RAM 到 0xBFFF，空洞起点变成 0xC000。
      cmd(8'h10, 32'h0000_C000, 32'h0, ST_BAD_ADDR, 32'h0, 44);   // RAM 之后的空洞
      cmd(8'h10, 32'hFFFF_B000, 32'h0, ST_BAD_ADDR, 32'h0, 45);   // MMIO 里未译码的槽

      // 设备存在、但归 DMA 独占 -> ST_OWN（新状态码，与"地址不存在"区分开）。
      // 顺带也验了 DM 能写 bus_ctrl_reg —— 写 OWN 本身就是一笔 MMIO 写。
      cmd(8'h20, 32'hFFFF_FC20, 32'h0000_0080, ST_OK, 32'h0000_0080, 46);  // OWN.gpio=1
      cmd(8'h10, 32'hFFFF_F800, 32'h0, ST_OWN, 32'h0, 47);
      cmd(8'h20, 32'hFFFF_FC20, 32'h0000_0000, ST_OK, 32'h0, 48);          // OWN 收回
      cmd(8'h10, 32'hFFFF_F800, 32'h0, ST_OK, 32'h0000_0055, 49);          // 又读得到了

      // BURST_W 跨过 RAM 边界：基址 0xBFFE，前 2 字节合法、第 3 字节撞空洞。
      //   （2026-10-17 data1-4 加深到 8K 后 RAM 末端从 0x7FFF 移到 0xBFFF。）
      // 逐字节事务的好处在这里体现 —— 不用做区间预检查，第一个坏地址自然把事务
      // 打回来，count 正好告诉主机"前多少字节真的落下去了"（⚠ 不回滚）。
      send_frame(8'h40, 32'h0000_BFFE, 32'h4, 1'b0);
      for (k = 0; k < 4; k = k + 1) host_send(8'hE0 + k);
      recv_resp(st, d, ok);
      chk32({24'h0, st}, 32'h0000_0004, 50);              // BAD_ADDR
      chk32({16'h0, d[31:16]}, 32'h0000_0002, 51);        // count = 2
      cmd(8'h10, 32'h0000_BFFE, 32'h0, ST_OK, 32'h0000_00E0, 52);
      cmd(8'h10, 32'h0000_BFFF, 32'h0, ST_OK, 32'h0000_00E1, 53);
      // 中止时多发的那一个字节不能污染后面的命令（停等流控要能自愈）
      cmd(8'h00, 32'h0, 32'h0, ST_OK, PING_MAGIC, 54);

      //==========================================================================
      // P3 新增功能（doc §2.3 / §3.4 / §3.5 / §3.7）
      //==========================================================================

      //---- M. ID / STAT ----------------------------------------------------------
      // CAPS：bit0-8 = P3 的能力位，bit12 = P3.5 的调试控制台（CSR 15）。
      cmd(8'h01, 32'h0, 32'h0, ST_OK, {16'h11FF, 8'h00, 8'h04}, 55);

      // 同步停机：跑到下一个 mpc==1（取指公操作最后一行）再停，于是停点是
      // **可复现**的指令边界。
      // 后面几条都依赖"停点固定"这件事，所以这里先把它钉住。
      cmd(8'h30, 32'h0000_0001, 32'h0, ST_OK, 32'h0000_0001, 56);

      send_frame(8'h02, 32'h0, 32'h0, 1'b0);
      recv_resp(st, d, ok);
      if (!ok || d[7] !== 1'b1 || d[15:8] !== R_HOST_HALT || d[5] !== 1'b1) begin
         $display("FAIL[57] STAT 不对 ok=%b d=%08x（期望 dbg_stop=1 reason=HOST_HALT 停点在边界）", ok, d);
         errors = errors + 1;
      end else
         $display("ok  [57] STAT dbg_stop=1 reason=HOST_HALT 边界=1 (d=%08x)", d);

      // 停点必须是取指公操作最后一行 —— 这是"总线干净 + PC 指向即将执行的指令"的来源
      // 2026-11 取指预取把 IF 压到 2 字，停机点从 mpc==3 挪到 mpc==1
      cmd(8'h11, 32'h0000_0012, 32'h0, ST_OK, 32'h0000_0001, 58);

      //---- N. 状态口：通用寄存器读 / 写 ------------------------------------------
      cmd(8'h11, 32'h0000_0000, 32'h0,         ST_OK, 32'h0000_0000, 59);
      cmd(8'h21, 32'h0000_0005, 32'h1234_5678, ST_OK, 32'h1234_5678, 60);
      cmd(8'h11, 32'h0000_0005, 32'h0,         ST_OK, 32'h1234_5678, 61);
      cmd(8'h11, 32'h0000_0006, 32'h0,         ST_OK, 32'h0000_0000, 62);
      cmd(8'h21, 32'h0000_0000, 32'hdead_beef, ST_RDONLY, 32'h0, 63);
      cmd(8'h21, 32'h0000_0010, 32'h0,         ST_RDONLY, 32'h0, 64);
      cmd(8'h11, 32'h0000_0030, 32'h0,         ST_BAD_ADDR, 32'h0, 65);  // 窗口上界 0x30

      //---- O. REGDMP：一次流式读回整窗，与逐个 REG_READ 对拍 ----------------------
      for (k = 0; k < 16; k = k + 1) begin
         send_frame(8'h11, k, 32'h0, 1'b0);
         recv_resp(st, d, ok);
         ref[k] = d;
      end
      send_frame(8'h42, 32'h0000_0000, 32'h0000_0010, 1'b0);
      recv_resp(st, d, ok);
      if (!ok || st !== ST_OK || d[15:0] !== 16'd64) begin
         $display("FAIL[66] REGDMP 头不对 ok=%b st=%02x d=%08x（期望 len=64）", ok, st, d);
         errors = errors + 1;
      end else begin
         rsum2 = 8'h0; nfail = 0;
         for (k = 0; k < 16; k = k + 1) begin
            rw = 32'h0;
            for (bi = 0; bi < 4; bi = bi + 1) begin
               host_recv(rb, ok2);
               if (!ok2) nfail = nfail + 1;
               rw = rw | ({24'h0, rb} << (8*bi));
               rsum2 = rsum2 + rb;
            end
            if (rw !== ref[k]) begin
               $display("      REGDMP 第 %0d 个字不符 got=%08x exp=%08x", k, rw, ref[k]);
               nfail = nfail + 1;
            end
         end
         host_recv(rb, ok2); if (rb !== ST_OK) nfail = nfail + 1;   // 尾: status
         host_recv(rb, ok2); if (rb !== rsum2) begin
            $display("      REGDMP 尾累加和不符 got=%02x exp=%02x", rb, rsum2);
            nfail = nfail + 1;
         end
         if (nfail != 0) begin
            $display("FAIL[66] REGDMP 载荷/尾字节有 %0d 处不对", nfail);
            errors = errors + 1;
         end else
            $display("ok  [66] REGDMP 16 个字 + 尾 {status,sum} 全对");
         expect_idle(ok);
         if (!ok) begin
            $display("FAIL[66] REGDMP 之后线上不是空闲"); errors = errors + 1;
         end
      end

      //---- P. BURST_R：流式读内存 -------------------------------------------------
      send_frame(8'h41, 32'h0000_0000, 32'h0000_0008, 1'b0);
      recv_resp(st, d, ok);
      if (!ok || st !== ST_OK || d[15:0] !== 16'd8) begin
         $display("FAIL[67] BURST_R 头不对 ok=%b st=%02x d=%08x", ok, st, d);
         errors = errors + 1;
      end else begin
         rsum2 = 8'h0; nfail = 0;
         for (k = 0; k < 8; k = k + 1) begin
            host_recv(rb, ok2);
            if (!ok2 || rb !== prog[k]) nfail = nfail + 1;
            rsum2 = rsum2 + rb;
         end
         host_recv(rb, ok2); if (rb !== ST_OK) nfail = nfail + 1;
         host_recv(rb, ok2); if (rb !== rsum2) nfail = nfail + 1;
         if (nfail != 0) begin
            $display("FAIL[67] BURST_R 载荷/尾字节有 %0d 处不对", nfail);
            errors = errors + 1;
         end else
            $display("ok  [67] BURST_R 8 字节 + 尾 {status,sum} 全对");
      end

      //---- Q. PC 断点：RESET 之后在 PC=0 断下 -------------------------------------
      // BPSET 的 data 编码：slot=data[1:0]、type=data[17:16]、en=data[20]、temp=data[21]
      cmd(8'h50, 32'h0000_0000, 32'h0010_0000, ST_OK, 32'h0010_0000, 68);
      cmd(8'h32, 32'h0, 32'h0, ST_OK, 32'h0, 69);      // RESET（复位后跑起来）
      recv_resp(st, d, ok);                            // 等**异步事件帧**
      if (!ok || st !== ST_EVT) begin
         $display("FAIL[70] 没收到断点事件帧 ok=%b st=%02x d=%08x", ok, st, d);
         errors = errors + 1;
      end else if (d[15:8] !== R_BP_PC || d[0] !== 1'b1) begin
         $display("FAIL[70] 事件内容不对 d=%08x（期望 reason=BP_PC, mask[0]=1）", d);
         errors = errors + 1;
      end else
         $display("ok  [70] 断点事件 reason=BP_PC mask=bit0 (d=%08x)", d);

      // 停点：PC 与 CUR_PC 都指向 0（pc+=4 **还没**发生），mpc 停在 1
      cmd(8'h11, 32'h0000_0011, 32'h0, ST_OK, 32'h0000_0000, 71);
      cmd(8'h11, 32'h0000_0010, 32'h0, ST_OK, 32'h0000_0000, 72);
      cmd(8'h11, 32'h0000_0012, 32'h0, ST_OK, 32'h0000_0001, 73);

      //---- R. STEP：三种粒度 ------------------------------------------------------
      // STEP_INST 1：从"即将执行 addr 0"走到"即将执行 addr 4"，正好一条指令
      cmd(8'h34, 32'h0000_0001, 32'h0000_0002, ST_OK, 32'h0000_0205, 74);
      cmd(8'h11, 32'h0000_0011, 32'h0, ST_OK, 32'h0000_0004, 75);
      cmd(8'h34, 32'h0000_0001, 32'h0000_0000, ST_OK, 32'h0000_0005, 76);  // STEP_CYCLE 1
      cmd(8'h34, 32'h0000_0001, 32'h0000_0001, ST_OK, 32'h0000_0105, 77);  // STEP_MICRO 1

      //---- S. 数据 watchpoint -----------------------------------------------------
      cmd(8'h51, 32'h0, 32'h0000_0000, ST_OK, 32'h0, 78);          // 清槽 0
      cmd(8'h33, 32'h0000_0004, 32'h0, ST_OK, 32'h0, 79);          // SET_PC = 0x4（那条 sw）
      cmd(8'h11, 32'h0000_0010, 32'h0, ST_OK, 32'h0000_0004, 80);  // PC 真的改了
      cmd(8'h11, 32'h0000_0012, 32'h0, ST_OK, 32'h0000_0000, 81);  // 且微码时序被复位（mpc=0）
      // type=WRITE(1)、en=1、slot=1
      cmd(8'h50, 32'hFFFF_F800, 32'h0011_0001, ST_OK, 32'h0011_0001, 82);
      cmd(8'h31, 32'h0, 32'h0, ST_OK, 32'h0, 83);                  // RESUME
      recv_resp(st, d, ok);
      if (!ok || st !== ST_EVT || d[15:8] !== R_WP_WRITE) begin
         $display("FAIL[84] watchpoint 事件不对 ok=%b st=%02x d=%08x（期望 reason=WP_WRITE）", ok, st, d);
         errors = errors + 1;
      end else
         $display("ok  [84] watchpoint 命中 reason=WP_WRITE (d=%08x)", d);

      //---- T. 看门狗 / ABORT ------------------------------------------------------
      cmd(8'h51, 32'h0, 32'h0000_0001, ST_OK, 32'h0, 85);          // 清槽 1
      cmd(8'h03, 32'h0000_0100, 32'h0, ST_OK, 32'h0000_0100, 86);  // 看门狗 = 256 拍
      cmd(8'h31, 32'h0, 32'h0, ST_OK, 32'h0, 87);                  // RESUME
      recv_resp(st, d, ok);
      if (!ok || st !== ST_EVT || d[15:8] !== R_RUN_TMO) begin
         $display("FAIL[88] 看门狗事件不对 ok=%b st=%02x d=%08x（期望 reason=RUN_TMO）", ok, st, d);
         errors = errors + 1;
      end else
         $display("ok  [88] 看门狗超时 reason=RUN_TMO (d=%08x)", d);

      cmd(8'h03, 32'h0, 32'h0, ST_OK, 32'h0, 89);                  // 关看门狗
      cmd(8'h31, 32'h0, 32'h0, ST_OK, 32'h0, 90);                  // RESUME（自由跑）
      repeat(500) @(posedge clk);
      cmd(8'h36, 32'h0, 32'h0, ST_OK, 32'h0, 91);                  // ABORT（Ctrl-C）
      send_frame(8'h02, 32'h0, 32'h0, 1'b0);
      recv_resp(st, d, ok);
      if (!ok || d[15:8] !== R_ABORT) begin
         $display("FAIL[92] ABORT 之后 STAT.reason 不是 ABORT（d=%08x）", d);
         errors = errors + 1;
      end else
         $display("ok  [92] ABORT 之后 reason=ABORT (d=%08x)", d);

      // 运行期间 STAT 必须照常能答（它不碰总线）—— 上面那条其实就是这个证明。
      // 再补一条：运行期间碰总线的命令仍然必须是 NOT_HALT。
      cmd(8'h31, 32'h0, 32'h0, ST_OK, 32'h0, 93);                  // RESUME
      cmd(8'h10, 32'h0000_0020, 32'h0, ST_NOT_HALT, 32'h0, 94);    // 跑着的时候读内存
      cmd(8'h36, 32'h0, 32'h0, ST_OK, 32'h0, 95);                  // 收回停机

      //---- T2. CSR 窗口（0x20-0x2F = CSR 0-15）--------------------------------------
      //   目前只有 CSR 0 = CTX（寄存器组号）。cpu 侧见 cpu_2bus_ver.v 的
      //   「CSR 文件」与 dbg_csr_* 侧带。
      //   ⚠ 这里同时证明一件事：CSR 写**不进 cpu_ce**，所以停机期间写一个 CSR
      //     只动那一个寄存器，mpc / alu_res / data_temp 一概不动
      //     —— 后面 [102] 的 RESET 之后程序照跑就是这条的兜底。
      cmd(8'h11, 32'h0000_0020, 32'h0,         ST_OK, 32'h0000_0000, 96);  // 读 CTX（开机在组 0）
      cmd(8'h21, 32'h0000_0020, 32'h0000_0005, ST_OK, 32'h0000_0005, 97);  // 写 CTX=5，回读
      cmd(8'h11, 32'h0000_0020, 32'h0,         ST_OK, 32'h0000_0005, 98);  // 再读，确认落地
      cmd(8'h21, 32'h0000_0021, 32'h0000_0007, ST_OK, 32'h0000_0000, 99);  // CSR 1 不存在：写不动
      cmd(8'h11, 32'h0000_0020, 32'h0,         ST_OK, 32'h0000_0005, 100); // 而且没被带偏

      //---- U. RESET 之后下载的程序照旧能跑起来（端到端收尾）------------------------
      cmd(8'h32, 32'h0, 32'h0, ST_OK, 32'h0, 101);
      n = 0;
      while (gpio !== 1'b1 && n < 4000) begin
         repeat(10) @(posedge clk);
         n = n + 1;
      end
      if (gpio !== 1'b1) begin
         $display("FAIL[102] P3 改动之后 RESET 跑不动下载的程序了");
         errors = errors + 1;
      end else
         $display("ok  [102] P3 之后 RESET 仍能跑起来（约 %0d 拍内）", n*10);

      //==========================================================================
      // V. 调试控制台（P3.5）：CPU 写 CSR 15 -> DM 捞走 -> 0x04 CON 取回
      //==========================================================================
      // 流程：HALT（BURST_W 要求停机）-> 下载测试程序 -> 先发一条 CON 让 DM 知道
      // "主机在看着"（否则没人轮询时 ready 恒 1、字符会被丢）-> RESET -> 逐字符取。
      cmd(8'h30, 32'h0, 32'h0, ST_OK, 32'h0, 103);

      bsum = 16'h0;
      send_frame(8'h40, 32'h0, clen, 1'b0);
      for (k = 0; k < clen; k = k + 1) begin
         host_send(cprog[k]);
         bsum = bsum + {8'h0, cprog[k]};
      end
      recv_resp(st, d, ok);
      if (!ok || st !== ST_OK || d[31:16] !== clen || d[15:0] !== bsum) begin
         $display("FAIL[103] 控制台测试程序下载失败 ok=%b st=%02x d=%08x", ok, st, d);
         errors = errors + 1;
      end else
         $display("ok  [103] 控制台测试程序已下载（%0d 字节）", clen);

      // 让 DM 进入"主机在看着"模式（con_watching 保持 CON_IDLE_MAX 拍，
      // 仿真里远长于本段测试）。
      con_read(con_pend, con_ch, con_drop, con_ok);
      if (!con_ok || con_pend !== 1'b0) begin
         $display("FAIL[103] RESET 之前 CON 就报 pending 了（pend=%b ok=%b）",
                  con_pend, con_ok);
         errors = errors + 1;
      end

      cmd(8'h32, 32'h0, 32'h0, ST_OK, 32'h0, 104);   // RESET：从 PC=0 跑它

      // 收 "Hi\n" 三个字符。每笔 CON 之间程序有足够时间（它就在轮询 CSR 15）。
      nchar = 0; ntry = 0;
      while (nchar < 3 && ntry < 200) begin
         con_read(con_pend, con_ch, con_drop, con_ok);
         ntry = ntry + 1;
         if (!con_ok) begin
            $display("FAIL[105] 第 %0d 次 CON 响应帧坏了", ntry);
            errors = errors + 1;
            ntry = 1000;
         end else if (con_drop !== 16'h0) begin
            $display("FAIL[105] CON 报告丢了 %0d 个字符（主机在看着，不该丢）", con_drop);
            errors = errors + 1;
            ntry = 1000;
         end else if (con_pend === 1'b1) begin
            con_got[nchar] = con_ch;
            nchar = nchar + 1;
         end
      end
      if (nchar < 3) begin
         $display("FAIL[105] 只收到 %0d 个字符（期望 Hi + 换行，共 3 个）", nchar);
         errors = errors + 1;
      end else if (con_got[0] !== 8'h48 || con_got[1] !== 8'h69 || con_got[2] !== 8'h0A) begin
         $display("FAIL[105] 字符不对：%02x %02x %02x（期望 48 69 0a）",
                  con_got[0], con_got[1], con_got[2]);
         errors = errors + 1;
      end else
         $display("ok  [105] 调试控制台收到 Hi+换行三个字符（%0d 次 CON 轮询）", ntry);

      // 程序接着**不等 ready** 连写了 'A' 'B' 'C'：只该留下最后一个 'C'，
      // 前两个被覆盖、计入丢弃计数 2。这一条验"程序不守规矩"时 DM 不挂死、
      // 也不会把字符堆起来（没有 FIFO）。
      con_read(con_pend, con_ch, con_drop, con_ok);
      if (!con_ok || con_pend !== 1'b1 || con_ch !== 8'h43 || con_drop !== 16'd2) begin
         $display("FAIL[106] 覆盖/丢弃计数不对（pend=%b ch=%02x drop=%0d ok=%b，期望 1/43/2）",
                  con_pend, con_ch, con_drop, con_ok);
         errors = errors + 1;
      end else
         $display("ok  [106] 不守 ready 连写 abc：只留 'C'、丢弃计数=2");

      // 取完之后不该再有 pending（防"重复上报 / 没清干净"），丢弃计数不该自己涨。
      con_read(con_pend, con_ch, con_drop, con_ok);
      if (!con_ok || con_pend !== 1'b0 || con_drop !== 16'd2) begin
         $display("FAIL[107] 取完之后不干净（pend=%b drop=%0d ok=%b）",
                  con_pend, con_drop, con_ok);
         errors = errors + 1;
      end else
         $display("ok  [107] 取完之后 pending=0、丢弃计数保持 2");

      // CSR 15 的读侧：位0 = ready。程序已经打完、pending=0 ⇒ 必须读回 1。
      //   （0x2F 走调试侧 CSR 窗，不碰总线、跑着也能读。）
      cmd(8'h11, 32'h0000_002F, 32'h0, ST_OK, 32'h0000_0001, 108);

      // 程序停在死循环里，不会继续写：收尾时控制台必须还是空的。
      con_read(con_pend, con_ch, con_drop, con_ok);
      if (!con_ok || con_pend !== 1'b0 || con_drop !== 16'd2) begin
         $display("FAIL[109] 收尾时控制台不干净（pend=%b drop=%0d ok=%b）",
                  con_pend, con_drop, con_ok);
         errors = errors + 1;
      end else
         $display("ok  [109] 收尾时控制台空、丢弃计数不再增长（=2）");

      //---- 汇总 ---------------------------------------------------------------------
      if (errors == 0) $display("=== PASS ===");
      else             $display("=== FAIL: %0d 项 ===", errors);
      $finish;
   end

endmodule
