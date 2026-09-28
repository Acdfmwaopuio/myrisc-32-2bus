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
// 编译运行（在 tops/uart-mem 目录，或 make sim）:
//   iverilog -D test -o /tmp/uart_mem_tb.vvp uart_mem_tb.v uart_mem_top.v \
//            uart_mem_core.v decd.v uart_rx_std_impl.v \
//            ../../devices/uart/uart-tx.v \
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
   // 检查（注意: errs 必须声明在 chk 之前, iverilog 不做前向引用）
   //--------------------------------------------------------------------------
   reg [7:0]  st;
   reg [31:0] dat;
   reg        ok;
   integer    errs = 0;
   integer    i;

   reg [31:0] t_addr [0:6];
   reg [7:0]  t_val  [0:6];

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
   //   全套约 25 个周期 ≈ 2.6 ms, 所以看门狗给 20 ms 的余量。
   //--------------------------------------------------------------------------
   initial begin
      #20000000;
      $display("  [FAIL] uart_mem_tb 全局超时");
      $display("###### uart_mem_tb: FAIL (timeout) ######");
      $fatal;
   end

endmodule
