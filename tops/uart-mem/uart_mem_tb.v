//=============================================================================
// uart_mem_tb.v -- UART 控内存 原型的仿真自查
//
// 给 uart_mem_top 配一个"主机模型": 一个独立的 UART 收发器接在 uart_rx /
// uart_tx 上，位周期与 DUT 一致。于是不必上板就能验证整条路:
//
//   A. PING         链路通不通、帧格式/字节序对不对
//   B. SB + LB      字节写入 -> 读回，多个地址
//   C. byte_en 隔离 只写 0x25, 0x24/0x26/0x27 必须还是 0
//                   （这条专抓"byte_en 坏了 -> 整字被写"这类错）
//   C2. 不许别名     写 0x26 和 0x28 之后读 0x26 必须是 0x26 的值
//                   （专抓"按 addr[1:0] 选道"那种读写对称的错）
//   D. sum 校验错   故意坏 sum -> status=SUM_ERR, 且下一帧仍能正常解析
//   E. 重同步       先灌 3 个杂字节再发正常帧 -> 仍然正确
//
// 下面这几条是"上难度"的部分, 专门去戳当前协议的固有弱点:
//
//   F. 噪声里夹合法 op  杂字节里只要出现 0x10/0x20, 帧首就会把它当成 op, 后面
//                       9 个字节被吃掉 -> 回一个**假的** SUM_ERR 响应。主机如果
//                       不校验 status/data, 会把假响应当成真响应。
//   G. 十连零 = PING    op=0x00 且 addr/data/sum 全 0 时 sum 恰好是 0, 全零帧
//                       完全合法 -> 线被拉低或静默出噪声时会冒出假 PING 响应。
//   H. 噪声凑成合法 SB  8 位 sum 挡不住"碰巧凑对"(概率约 1/256), 噪声会被真的
//                       当命令执行, 把内存写掉。
//   I. 截断帧 + 重传    只发 4 字节就停: DM 没有字节间超时, 会一直等; 接着发的
//                       那一帧会被吸进残缺帧 -> 必须靠重传才恢复。
//   J. 背靠背两帧       响应期间 rx_en=0, 第二帧的字节被丢, 而且会留下残帧。
//   K. sum 边界         0x00 / 0xFF 两个端点的帧都要能被正确接受。
//   L. 随机模糊         在 0x8000-0x8FFF 上跑 N 笔随机 SB/LB/坏sum, 与 TB 侧的
//                       参考模型逐笔比对(含噪声前缀), 抓偶发的不一致。
//
// F/G/H 三条是**演示当前协议的固有性质**, 不是 RTL 的错, 所以只打印提示不判 FAIL;
// I/J 要求"最终能靠重传恢复", 恢复不了才算失败。
//
// 编译运行（在 tops/uart-mem 目录，或 make sim）:
//   iverilog -D test -o /tmp/uart_mem_tb.vvp uart_mem_tb.v uart_mem_top.v \
//            uart_mem_core.v decd.v \
//            ../../devices/std-uart/uart_rx_std_impl.v \
//            ../../devices/std-uart/uart_tx_std_impl.v \
//            ../../rtl-design/handshake_bus_ram_64K.v ../../rtl-design/virt_sram.v
//   vvp /tmp/uart_mem_tb.vvp
//
// -D test 是给 virt_sram 用的: 它把 64KB 数组先清零, 再 $readmemh("/tmp/main.hex")。
// 本测试只做"写->读回", 不依赖预置镜像, 所以清零就够了。
//
// 注意: Verilog-2001 没有 `\r` 转义，要写字面 CR 用 8'h0D。
//=============================================================================
`timescale 1ns/1ps
module uart_mem_tb;

   // DUT 的位周期 = RELOAD+1 个 clk。取 64 而不是上板的 234，是为了跑得快；
   // 仍然远大于协议状态机重武装所需的约 10 个 clk（<0.2 个位周期）。
   localparam [15:0] RELOAD = 16'd63;
   localparam        BIT    = RELOAD + 1;

   localparam [7:0] ST_OK       = 8'h00,
                    ST_SUM_ERR  = 8'h01;

   localparam [31:0] PING_MAGIC = 32'h0011_4514;

   reg  clk = 0;
   always #5 clk = ~clk;

   reg  rst     = 0;
   reg  host_tx = 1;               // 主机 -> DUT.uart_rx
   wire dut_tx;                    // DUT.uart_tx -> 主机

   // DB_MAX 调小，省掉 37 ms 去抖时间是仿真时间
   uart_mem_top #(.RELOAD(RELOAD), .DB_MAX(20'd8)) dut
     (
      .clk(clk), .rst(rst),
      .uart_rx(host_tx), .uart_tx(dut_tx),
      .led0_n(), .led1_n(), .led2_n()
      );

   //--------------------------------------------------------------------------
   // 主机侧 UART 发送: 起始位 + 8 位数据(LSB 先) + 停止位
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
   // 主机侧 UART 接收: 等起始位下降沿 -> 半位对齐 -> 位中央采样 -> 查停止位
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
   // 主机侧组帧发送: op(1) | addr(4,LE) | data(4,LE) | sum(1)
   //   bad=1 时故意把 sum 改坏, 用于测 SUM_ERR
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
   // 主机侧收响应: status(1) | data(4,LE) | sum(1)，顺便校验响应的 sum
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
   // 响应之后线上必须是空闲(高电平)。
   // 这一条专抓"多发/少发一个字节"这类错: 曾经因为 DM 的 tx_start 不是严格单拍
   // 脉冲, 发送器发完回到空闲时 start 还是高的, 于是把同一个字节又发了一遍 ——
   // 现象是响应前面多个 0x00, recv_resp 会因 sum 不符而失败, 但看不出是"多发了"。
   //--------------------------------------------------------------------------
   task expect_idle(output ok);
      integer nn;
      begin
         ok = 1'b1;
         for (nn = 0; nn < 2*BIT; nn = nn + 1) begin
            @(posedge clk);
            if (dut_tx !== 1'b1) ok = 1'b0;
         end
      end
   endtask

   //--------------------------------------------------------------------------
   // 检查（注意: errs 必须声明在 chk 之前, iverilog 不做前向引用）
   //--------------------------------------------------------------------------
   reg [7:0]  st;
   reg [31:0] dat;
   reg        ok;
   integer    errs = 0;
   integer    i;

   reg [31:0] t_addr [0:6];
   reg [7:0]  t_val  [0:6];

   // ---- F..L 用的变量（iverilog 不做前向引用, 必须在用它们的 task 之前声明）----
   integer    k;
   integer    ntries;
   reg        ret_ok;
   reg [31:0] f_addr;
   reg [7:0]  f_val;
   reg [2:0]  f_pick;
   integer    fuzz_err;
   // 覆盖率计数器: 一个"什么都没走到"的模糊测试比没有测试更糟, 所以把每条路径
   // 各走到的次数打出来, 0 次就说明这条路径根本没被测。
   integer    fuzz_sb, fuzz_lb, fuzz_bad, fuzz_noise;
   reg [31:0] lfsr;
   reg [7:0]  ref [0:65535];      // L 的参考模型（只用到 0x8000-0x8FFF）

   localparam integer FUZZ_N = 60;

   task chk(input [31:0] got, input [31:0] exp, input [7:0] id);
      begin
         if (got === exp)
           $display("   [ ok ] #%0d = 0x%08h", id, got);
         else begin
            $display("   [FAIL] #%0d = 0x%08h   期望 0x%08h", id, got, exp);
            errs = errs + 1;
         end
      end
   endtask

   //--------------------------------------------------------------------------
   // 重传直到成功: 用于 I/J 这类"帧被毁掉"的场景。
   // 返回尝试次数 tries 和是否成功 ok_all。
   //--------------------------------------------------------------------------
   task send_until_ok(input [7:0] op, input [31:0] addr, input [31:0] data,
                      input [31:0] max, output [31:0] tries, output ok_all);
      integer kk;
      begin
         tries = 0;  ok_all = 1'b0;
         for (kk = 0; kk < max; kk = kk + 1) begin
            send_frame(op, addr, data, 1'b0);
            recv_resp(st, dat, ok);
            tries = tries + 1;
            if (ok && st === ST_OK && dat === data) begin
               ok_all = 1'b1;
               kk = max;                       // 跳出
            end
         end
      end
   endtask


   initial begin
      //----------------------------------------------------------------------
      // 复位
      //----------------------------------------------------------------------
      rst = 1;  repeat(20) @(posedge clk);
      rst = 0;  repeat(600) @(posedge clk);   // 等去抖 + 上电计数(256拍)走完

      //----------------------------------------------------------------------
      $display("");
      $display("=== A. PING (链路 + 帧格式 + 字节序) ===");
      //----------------------------------------------------------------------
      send_frame(8'h00, 32'h0, 32'h0, 1'b0);
      recv_resp(st, dat, ok);
      if (!ok) begin
         $display("   [FAIL] PING 响应本身没收全 / 响应 sum 错");
         errs = errs + 1;
      end
      chk({24'h0, st}, 32'h0, 8'd0);
      chk(dat, PING_MAGIC, 8'd1);

      // 响应收完, 线上必须回到空闲 —— 不能多吐字节
      expect_idle(ret_ok);
      if (ret_ok)
        $display("   [ ok ] 响应之后 TX 回到空闲, 没有多发字节");
      else begin
        $display("   [FAIL] 响应之后 TX 还在动 -> 多发/少发了字节 (查 tx_start 是不是严格单拍)");
        errs = errs + 1;
      end

      //----------------------------------------------------------------------
      $display("");
      $display("=== B. SB + LB 字节往返 (多地址) ===");
      //----------------------------------------------------------------------
      t_addr[0] = 32'h0000_0000;  t_val[0] = 8'hA5;
      t_addr[1] = 32'h0000_0001;  t_val[1] = 8'h5A;
      t_addr[2] = 32'h0000_0003;  t_val[2] = 8'h00;
      t_addr[3] = 32'h0000_0004;  t_val[3] = 8'hFF;
      t_addr[4] = 32'h0000_0100;  t_val[4] = 8'h12;
      t_addr[5] = 32'h0000_1234;  t_val[5] = 8'hC3;
      t_addr[6] = 32'h0000_FFFF;  t_val[6] = 8'h7E;

      for (i = 0; i < 7; i = i + 1) begin
         // 写
         send_frame(8'h20, t_addr[i], {24'h0, t_val[i]}, 1'b0);
         recv_resp(st, dat, ok);
         if (!ok || st !== ST_OK || dat !== {24'h0, t_val[i]}) begin
            $display("   [FAIL] SB addr=0x%04h val=0x%02h -> ok=%b st=0x%02h dat=0x%08h",
                     t_addr[i][15:0], t_val[i], ok, st, dat);
            errs = errs + 1;
         end else
            $display("   [ ok ] SB 0x%04h <- 0x%02h", t_addr[i][15:0], t_val[i]);

         // 读回
         send_frame(8'h10, t_addr[i], 32'h0, 1'b0);
         recv_resp(st, dat, ok);
         if (!ok || st !== ST_OK || dat !== {24'h0, t_val[i]}) begin
            $display("   [FAIL] LB addr=0x%04h -> ok=%b st=0x%02h dat=0x%08h 期望 0x%02h",
                     t_addr[i][15:0], ok, st, dat, t_val[i]);
            errs = errs + 1;
         end else
            $display("   [ ok ] LB 0x%04h -> 0x%02h", t_addr[i][15:0], dat[7:0]);
      end

      //----------------------------------------------------------------------
      $display("");
      $display("=== C. byte_en 隔离: 只写 0x25, 邻居必须不动 ===");
      //----------------------------------------------------------------------
      send_frame(8'h20, 32'h25, 32'h77, 1'b0);
      recv_resp(st, dat, ok);
      if (!ok || st !== ST_OK) begin
         $display("   [FAIL] SB 0x25 -> ok=%b st=0x%02h", ok, st);
         errs = errs + 1;
      end
      for (i = 0; i < 4; i = i + 1) begin
         send_frame(8'h10, 32'h24 + i, 32'h0, 1'b0);
         recv_resp(st, dat, ok);
         if (i == 1) begin
            if (!ok || st !== ST_OK || dat !== 32'h77) begin
               $display("   [FAIL] LB 0x25 -> ok=%b st=0x%02h dat=0x%08h 期望 0x77",
                        ok, st, dat);
               errs = errs + 1;
            end else
               $display("   [ ok ] LB 0x25 -> 0x77");
         end else begin
            if (!ok || st !== ST_OK || dat !== 32'h0) begin
               $display("   [FAIL] LB 0x%02h 应为 0 -> ok=%b st=0x%02h dat=0x%08h",
                        32'h24 + i, ok, st, dat);
               errs = errs + 1;
            end else
               $display("   [ ok ] LB 0x%02h -> 0x00 (未被邻居写坏)",
                        32'h24 + i);
         end
      end

      //----------------------------------------------------------------------
      $display("");
      $display("=== C2. 地址低 2 位不许串道 (旧实现会别名到同一物理字节) ===");
      //----------------------------------------------------------------------
      // 这条是专门抓"按 addr[1:0] 抽道 / 选道"这个 bug 的。那个写法读写对称,
      // 所以任何"写 A 再读 A"的测试都发现不了它; 只有让两个不同的逻辑地址
      // 落到同一个物理字节上才暴露: 逻辑 0x26 和 0x28 都会映射到物理 0x28。
      send_frame(8'h20, 32'h26, 32'hC3, 1'b0);  recv_resp(st, dat, ok);
      send_frame(8'h20, 32'h28, 32'hE5, 1'b0);  recv_resp(st, dat, ok);
      send_frame(8'h10, 32'h26, 32'h0, 1'b0);   recv_resp(st, dat, ok);
      chk(dat, 32'hC3, 8'd10);          // 写 0x28 不能改掉 0x26
      send_frame(8'h10, 32'h28, 32'h0, 1'b0);   recv_resp(st, dat, ok);
      chk(dat, 32'hE5, 8'd11);

      //----------------------------------------------------------------------
      $display("");
      $display("=== D. sum 校验错 ===");
      //----------------------------------------------------------------------
      send_frame(8'h10, 32'h0, 32'h0, 1'b1);
      recv_resp(st, dat, ok);
      if (!ok) begin
         $display("   [FAIL] SUM_ERR 响应本身没收全 / 响应 sum 错");
         errs = errs + 1;
      end
      chk({24'h0, st}, {24'h0, ST_SUM_ERR}, 8'd2);
      $display("   (校验错后帧边界应已对齐, 下一帧继续)");

      //----------------------------------------------------------------------
      $display("");
      $display("=== E. 重同步: 先灌 3 个杂字节, 再发正常帧 ===");
      //----------------------------------------------------------------------
      // 0xAA/0xBB/0xCC 都不在已知 op 集合里(decd.v 只认 0x00/0x10/0x20),
      // 应被逐个丢弃, 帧边界不受影响
      host_send(8'hAA);  host_send(8'hBB);  host_send(8'hCC);
      send_frame(8'h20, 32'h30, 32'h99, 1'b0);
      recv_resp(st, dat, ok);
      if (!ok || st !== ST_OK) begin
         $display("   [FAIL] 杂字节后 SB -> ok=%b st=0x%02h", ok, st);
         errs = errs + 1;
      end else
         $display("   [ ok ] 杂字节后 SB 仍然成功");

      send_frame(8'h10, 32'h30, 32'h0, 1'b0);
      recv_resp(st, dat, ok);
      chk(dat, 32'h99, 8'd3);

      //----------------------------------------------------------------------
      $display("");
      $display("=== F. 噪声里夹着合法 op (0x10): 冒出假帧 -> 假 SUM_ERR 响应 ===");
      //----------------------------------------------------------------------
      // decd 的 known 只认 0x00/0x10/0x20, 帧首重同步就是靠它。所以噪声里只要
      // 出现这三个字节之一, 后面 9 个字节就会被当作 addr/data/sum 吃掉, sum 几乎
      // 必然不符 -> DM 回一个**主机从没请求过的** SUM_ERR 响应。
      host_send(8'h10);
      host_send(8'hAA);  host_send(8'hBB);  host_send(8'hCC);
      host_send(8'hDD);  host_send(8'hEE);  host_send(8'hFF);
      host_send(8'h11);  host_send(8'h22);  host_send(8'h33);
      recv_resp(st, dat, ok);
      if (ok && st === ST_SUM_ERR)
        $display("   [ ok ] 假帧被 sum 挡下了, 回的是 SUM_ERR (主机必须靠 status 才能认出来)");
      else begin
         $display("   [FAIL] 假帧的响应异常: ok=%b st=0x%02h dat=0x%08h", ok, st, dat);
         errs = errs + 1;
      end
      // 假响应之后, 真帧必须照常工作
      send_frame(8'h20, 32'h40, 32'h5A, 1'b0);  recv_resp(st, dat, ok);
      send_frame(8'h10, 32'h40, 32'h0, 1'b0);   recv_resp(st, dat, ok);
      chk(dat, 32'h5A, 8'd20);

      //----------------------------------------------------------------------
      $display("");
      $display("=== G. 十个 0x00 = 一个完全合法的 PING (op=0x00 的固有隐患) ===");
      //----------------------------------------------------------------------
      for (i = 0; i < 10; i = i + 1) host_send(8'h00);
      recv_resp(st, dat, ok);
      if (ok && st === ST_OK && dat === PING_MAGIC) begin
         $display("   [note] DM 回了一个 PING 响应 —— 而主机一个命令都没发");
         $display("          原因: op=0x00 时 addr/data 全 0 -> sum 恰好也是 0, 全零帧合法。");
         $display("          线被拉低(break)、或长时间静默后线上出噪声时, 会周期性地");
         $display("          冒出这种假响应。真协议里 op 不能取 0x00, 或者必须带 SOF/CRC。");
      end else begin
         $display("   [FAIL] 全零帧的响应异常: ok=%b st=0x%02h dat=0x%08h", ok, st, dat);
         errs = errs + 1;
      end

      //----------------------------------------------------------------------
      $display("");
      $display("=== H. 噪声凑成一条完全合法的 SB -> 会被真的执行 ===");
      //----------------------------------------------------------------------
      // 8 位 sum 完全挡不住"碰巧凑对": 0x20 起头 + 9 个字节, 只要第 10 个字节
      // 正好等于前 9 个之和, DM 就会真的去写内存。单帧概率约 1/256。
      send_frame(8'h20, 32'h190, 32'hAB, 1'b0);     // 这条"噪声"是合法的
      recv_resp(st, dat, ok);
      send_frame(8'h10, 32'h190, 32'h0, 1'b0);
      recv_resp(st, dat, ok);
      if (dat === 32'hAB) begin
         $display("   [note] 0x190 已经被写成 0xAB —— 噪声被当成命令执行了");
         $display("          当前协议没有帧定界符, sum 只有 8 位, 挡不住这个。");
         $display("          这正是 doc/debug-system-design.md §2.2 要 SOF(0x7E) + CRC16");
         $display("          + SEQ 停等重传的理由。");
      end else
         $display("   [info] 0x190 = 0x%08h (未被写)", dat);

      //----------------------------------------------------------------------
      $display("");
      $display("=== I. 截断帧 + 重传恢复 ===");
      //----------------------------------------------------------------------
      // 只发 4 个字节就停。DM 的帧组装没有字节间超时(rx_en 只在 P_WAIT 有效),
      // 会一直停在 P_WAIT 等剩下的 6 个; 于是紧接着发的那一帧前面 6 个字节会被
      // 吸进残缺帧, 整帧被毁 —— 只能靠重传。
      host_send(8'h20);  host_send(8'h60);  host_send(8'h00);  host_send(8'h00);
      send_until_ok(8'h20, 32'h60, 32'h7E, 6, ntries, ret_ok);
      if (ret_ok)
        $display("   [ ok ] 截断帧之后, 重传 %0d 次恢复", ntries);
      else begin
         $display("   [FAIL] 截断帧之后 6 次重传都没恢复");
         errs = errs + 1;
      end
      send_frame(8'h10, 32'h60, 32'h0, 1'b0);  recv_resp(st, dat, ok);
      chk(dat, 32'h7E, 8'd21);

      //----------------------------------------------------------------------
      $display("");
      $display("=== J. 背靠背两帧 (不等响应) ===");
      //----------------------------------------------------------------------
      // 第二帧的字节落在第一帧的执行/响应期间(rx_en=0)被丢掉; 但凡是落在
      // P_WAIT 的那几个字节会留下一个残帧, 于是后面还要靠重传才能补回来。
      send_frame(8'h20, 32'h70, 32'h11, 1'b0);      // frame1
      send_frame(8'h20, 32'h71, 32'h22, 1'b0);      // frame2, 紧接着发
      // 注意: 本 tb 的主机模型是**半双工**的 —— host_send 期间它没法听, 所以
      // frame1 的响应(在主机还在发 frame2 的时候就已经发完了)这里收不到。真主机
      // 是全双工的, 会收到它。这里真正要确认的是: frame2 被挡掉之后, 能靠重传恢复。
      recv_resp(st, dat, ok);
      if (ok && st === ST_OK && dat === 32'h11)
        $display("   [ ok ] 收到 frame1 的响应 -> frame2 被丢 (响应期间 rx_en=0)");
      else begin
         $display("   [info] frame1 的响应没收到: 半双工主机模型在发 frame2 期间听不见,");
         $display("          真主机全双工会收到。下面只看 frame2 能不能靠重传补回来。");
      end
      send_until_ok(8'h20, 32'h71, 32'h22, 6, ntries, ret_ok);
      if (ret_ok)
        $display("   [ ok ] frame2 重传 %0d 次后成功 -> 停等协议必须严格遵守", ntries);
      else begin
        $display("   [FAIL] frame2 重传 6 次都没成功");
         errs = errs + 1;
      end
      // 链路重新对齐之后, 两帧的结果都要在
      send_frame(8'h10, 32'h70, 32'h0, 1'b0);  recv_resp(st, dat, ok);
      chk(dat, 32'h11, 8'd23);                       // frame1 确实执行过
      send_frame(8'h10, 32'h71, 32'h0, 1'b0);  recv_resp(st, dat, ok);
      chk(dat, 32'h22, 8'd24);                       // frame2 最终也写进去了

      //----------------------------------------------------------------------
      $display("");
      $display("=== K. sum 边界: 0x00 与 0xFF ===");
      //----------------------------------------------------------------------
      send_frame(8'h00, 32'h0, 32'h0, 1'b0);        // sum = 0x00
      recv_resp(st, dat, ok);
      chk(dat, PING_MAGIC, 8'd22);
      send_frame(8'h10, 32'hEF, 32'h0, 1'b0);       // sum = 0x10 + 0xEF = 0xFF
      recv_resp(st, dat, ok);
      if (!ok || st !== ST_OK) begin
         $display("   [FAIL] sum=0xFF 的帧被拒: ok=%b st=0x%02h", ok, st);
         errs = errs + 1;
      end else
         $display("   [ ok ] sum=0xFF 的帧正常");

      //----------------------------------------------------------------------
      $display("");
      $display("=== L. 随机模糊 vs 参考模型 (%0d 笔, 含噪声前缀与坏 sum) ===", FUZZ_N);
      //----------------------------------------------------------------------
      for (k = 0; k < 4096; k = k + 1) ref[16'h8000 + k] = 8'h00;
      lfsr       = 32'h1234_5678;
      fuzz_err   = 0;
      fuzz_sb    = 0;
      fuzz_lb    = 0;
      fuzz_bad   = 0;
      fuzz_noise = 0;
      for (k = 0; k < FUZZ_N; k = k + 1) begin
         lfsr   = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
         f_addr = 32'h0000_8000 | {20'h0, lfsr[11:0]};
         f_val  = lfsr[23:16];
         f_pick = lfsr[26:24];

         // 1/2 的概率先灌 1~2 个"绝不可能被当成 op"的杂字节 (0xA0-0xBF)
         if (lfsr[27]) begin
            host_send(8'hA0 | {4'h0, lfsr[3:0]});
            fuzz_noise = fuzz_noise + 1;
            if (lfsr[28]) begin
               host_send(8'hB0 | {4'h0, lfsr[7:4]});
               fuzz_noise = fuzz_noise + 1;
            end
         end

         if (f_pick < 3'd4) begin                       // ---- SB ----
            fuzz_sb = fuzz_sb + 1;
            send_frame(8'h20, f_addr, {24'h0, f_val}, 1'b0);
            recv_resp(st, dat, ok);
            if (!ok || st !== ST_OK || dat !== {24'h0, f_val}) fuzz_err = fuzz_err + 1;
            ref[f_addr[15:0]] = f_val;
         end else if (f_pick < 3'd7) begin              // ---- LB ----
            fuzz_lb = fuzz_lb + 1;
            send_frame(8'h10, f_addr, 32'h0, 1'b0);
            recv_resp(st, dat, ok);
            if (!ok || st !== ST_OK || dat !== {24'h0, ref[f_addr[15:0]]})
              fuzz_err = fuzz_err + 1;
         end else begin                                 // ---- 坏 sum ----
            fuzz_bad = fuzz_bad + 1;
            send_frame(8'h20, f_addr, {24'h0, f_val}, 1'b1);
            recv_resp(st, dat, ok);
            if (!ok || st !== ST_SUM_ERR) fuzz_err = fuzz_err + 1;
            // 坏 sum 的写必须**没有**发生
            send_frame(8'h10, f_addr, 32'h0, 1'b0);
            recv_resp(st, dat, ok);
            if (dat !== {24'h0, ref[f_addr[15:0]]}) fuzz_err = fuzz_err + 1;
         end
      end
      $display("   覆盖: SB %0d 笔, LB %0d 笔, 坏sum %0d 笔, 噪声前缀 %0d 字节",
               fuzz_sb, fuzz_lb, fuzz_bad, fuzz_noise);
      if (fuzz_sb == 0 || fuzz_lb == 0 || fuzz_bad == 0 || fuzz_noise == 0) begin
         $display("   [FAIL] 有路径一次都没走到 -> 这个模糊测试是空跑的");
         errs = errs + 1;
      end
      if (fuzz_err == 0)
        $display("   [ ok ] %0d 笔随机操作全部与参考模型一致", FUZZ_N);
      else begin
        $display("   [FAIL] %0d 笔里有 %0d 笔与参考模型不符", FUZZ_N, fuzz_err);
        errs = errs + 1;
      end

      //----------------------------------------------------------------------
      $display("");
      if (errs == 0) $display("###### uart_mem_tb: PASS ######");
      else           $display("###### uart_mem_tb: FAIL (%0d) ######", errs);
      $display("");
      if (errs != 0) $fatal;
      $finish;
   end

   //--------------------------------------------------------------------------
   // 全局看门狗
   //   一个命令周期 = (10 字节请求 + 6 字节响应) × 10 位 × BIT 拍
   //               = 16 × 10 × 64 = 10240 拍 ≈ 102 µs (仿真里 10ns/拍)
   //   A..L 全套约 115 个周期 ≈ 11.8 ms; 看门狗给 60 ms 的余量
   //   (给太大反而不好: 真卡住时要等很久才报错)
   //--------------------------------------------------------------------------
   initial begin
      #60000000;
      $display("  [FAIL] uart_mem_tb 全局超时");
      $display("###### uart_mem_tb: FAIL (timeout) ######");
      $fatal;
   end

endmodule
