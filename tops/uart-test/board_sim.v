`timescale 1ns/1ps
//=============================================================================
// board_sim.v -- uart_test_top (上板外壳) 的仿真自查
//
// 给上板外壳配一个"主机模型": 一个独立的 UART 发送器 + 接收器, 分别接到 DUT 的
// uart_rx / uart_tx, 位周期与外壳一致。于是不必上板就能验证:
//
//   A. banner  —— 外壳的字符表、位序、波特率、TX 通路
//   B. 回显    —— 收一字节 -> 原样回显的全环路, 含 RX 通路与总线定序器
//
// 这样在 make just_run 之前就能排掉外壳自身的逻辑错误, 上板只暴露真实的
// 电气/接线/波特率偏差问题。
//
// 依赖: uart_test_top.v + devices/uart/uart-tx.v + devices/uart/uart-rx.v
//
// 编译运行 (在 tops/uart-test 目录, 或 make sim):
//   iverilog -o /tmp/board_sim.vvp board_sim.v uart_test_top.v \
//            ../../devices/uart/uart-tx.v ../../devices/uart/uart-rx.v && vvp /tmp/board_sim.vvp
//
// 注意: Verilog-2001 没有 `\r` 转义符, 字符串里写 "\r" 只会得到字母 r。
//       所以 banner 的期望值用拼接 {..., 8'h0D, 8'h0A} 构造, 不要用转义。
//=============================================================================
module board_sim;

   // 与 uart_test_top 默认 RELOAD=233 一致: 位周期 = reload+1 = 234 个 clk
   localparam BIT = 234;
   localparam BANNER_LEN = 19;

   reg  clk = 0;
   always #5 clk = ~clk;      // 仿真里逻辑与频率无关, 取 10ns 周期让波形好看

   reg  rst     = 0;
   reg  host_tx = 1;          // 主机 -> DUT.uart_rx
   wire dut_tx;               // DUT.uart_tx -> 主机

   uart_test_top dut(
      .clk(clk), .rst(rst),
      .uart_rx(host_tx),
      .uart_tx(dut_tx),
      .led0_n(), .led1_n(), .led2_n());

   //--------------------------------------------------------------------------
   // 主机侧 UART 发送: 起始位 + 8 位数据(LSB 先) + 停止位
   //--------------------------------------------------------------------------
   task host_send(input [7:0] b);
      integer i;
      begin
         host_tx = 1'b0;  repeat(BIT) @(posedge clk);
         for(i = 0; i < 8; i = i + 1) begin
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
         if (dut_tx !== 1'b0) ok = 1'b0;         // 一直没有起始位
         else begin
            repeat(BIT/2) @(posedge clk);
            if (dut_tx !== 1'b0) ok = 1'b0;      // 起始位中央应为 0
            for(i = 0; i < 8; i = i + 1) begin
               repeat(BIT) @(posedge clk);
               b[i] = dut_tx;
            end
            repeat(BIT) @(posedge clk);
            if (dut_tx !== 1'b1) ok = 1'b0;      // 停止位应为 1
         end
      end
   endtask

   reg [7:0]      rb;
   reg            ok;
   reg [8*BANNER_LEN-1:0] got, expect_str;
   integer        errs = 0, i;
   reg [7:0]      tb_bytes [0:4];

   initial begin
      // 期望 banner: 用拼接构造 CR/LF, 不用 "\r" 转义
      expect_str = {"MyRISC-32 UART OK", 8'h0D, 8'h0A};
      tb_bytes[0] = 8'h55;  tb_bytes[1] = 8'hAA;  tb_bytes[2] = 8'h00;
      tb_bytes[3] = 8'hFF;  tb_bytes[4] = 8'h78;

      rst = 1;  repeat(20) @(posedge clk);
      rst = 0;
      repeat(400) @(posedge clk);       // 等外壳内部 256 拍上电复位走完

      //----------------------------------------------------------------------
      $display("");
      $display("=== A. banner (字符表 + 位序 + 波特率 + TX 通路) ===");
      //----------------------------------------------------------------------
      got = 0;
      for (i = 0; i < BANNER_LEN; i = i + 1) begin
         host_recv(rb, ok);
         got = {got[8*(BANNER_LEN-1)-1:0], rb};
      end
      $display("   收到: %s", got);
      if (got === expect_str) begin
         $display("   [ ok ] banner 完全正确");
      end else begin
         $display("   [FAIL] banner 不符");
         $display("          期望: %s", expect_str);
         errs = errs + 1;
      end

      //----------------------------------------------------------------------
      $display("");
      $display("=== B. 回显 (RX 通路 + 总线定序器 + 全环路) ===");
      //----------------------------------------------------------------------
      for (i = 0; i < 5; i = i + 1) begin
         // 模拟主机侧延迟: 真实主机是 USB 的毫秒级, 而外壳是"回显完才重新武装",
         // 所以主机必须等回显到了再发下一个。这里留 3 个位周期代表这段间隔。
         repeat(BIT*3) @(posedge clk);
         host_send(tb_bytes[i]);
         host_recv(rb, ok);
         if (rb === tb_bytes[i] && ok)
           $display("   发 0x%02h -> 收 0x%02h   [ ok ]", tb_bytes[i], rb);
         else begin
           $display("   发 0x%02h -> 收 0x%02h   [FAIL] (ok=%b)", tb_bytes[i], rb, ok);
           errs = errs + 1;
         end
      end

      //----------------------------------------------------------------------
      $display("");
      if (errs == 0) $display("###### board_sim: PASS ######");
      else           $display("###### board_sim: FAIL (%0d) ######", errs);
      $display("");
      if (errs != 0) $fatal;           // 非零退出码, 便于脚本判断
      $finish;
   end

   // 全局看门狗
   initial begin
      #5000000;
      $display("  [FAIL] board_sim 全局超时");
      $display("###### board_sim: FAIL (timeout) ######");
      $fatal;
   end

endmodule
