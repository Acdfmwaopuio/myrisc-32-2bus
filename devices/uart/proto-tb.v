`timescale 1ns/1ps
//=============================================================================
// proto-tb.v -- devices/uart 总线握手协议 + 收发功能验证
//
// 为什么需要这个 tb
// -----------------
//   tx-tb.v / rx-tb.v 只把 req_valid 置位一拍就撤, 从不检查 req_done; 并且用
//   层次引用直接抓内部寄存器 (rx-tb.v 把 .req_rdata() 悬空后读 urx.data),
//   因此它们绕过了总线协议本身。
//
//   历史事实: uart_tx 曾经在寄存器读/写时永远不产生 req_done (寄存器应答态是
//   12, 而 req_done = (status==10)), 而真实主机 (cpu_2bus_ver.v 的微码把
//   req_done 接进 mc_wait_signals) 会一直等它 —— CPU 永久挂死。那两个 tb
//   对此全部"通过"。
//
// 本 tb 的纪律
// ------------
//   1. 每个事务都走完整协议:
//        等 req_ready -> 拉 req_valid -> 断言 req_done 在超时前出现 -> 撤 req_valid
//   2. 未实现地址也必须按时应答 (防挂死回归)
//   3. TX 只从端口 tx 做黑盒解码: 起始位 / 8 个数据位(LSB 先) / 停止位 / 位周期
//   4. RX 只从端口 rx 灌入真实帧, 再经总线读回, 不引用任何内部信号
//
// 编译运行 (本文件与同目录其他 *-tb.v 都叫 module tb, 必须单独编译)
// ------------------------------------------------------------------
//   iverilog -o /tmp/proto.vvp devices/uart/proto-tb.v \
//            devices/uart/uart-tx.v devices/uart/uart-rx.v && vvp /tmp/proto.vvp
//
// 退出码: 全部通过为 0, 有失败为 1 (便于脚本判断)
//=============================================================================
module tb;

   //--------------------------------------------------------------------------
   // 位周期: 写 addr2 = BIT-1。仿真取小值加速, 不影响协议正确性判断。
   //--------------------------------------------------------------------------
   localparam BIT           = 32;          // 每个位的时钟数
   localparam [15:0] RELOAD = BIT - 1;     // uart_tx/rx 的位周期 = reload + 1
   localparam TIMEOUT       = 20000;       // 单事务超时(时钟数), 一帧约 10*BIT, 余量足够
   localparam WATCHDOG      = 5000000;     // 全局超时(ns), 留足让每个挂死点都能报出来

   reg clk = 0, rst = 1;
   always #5 clk = ~clk;

   //========================== uart_tx 及其总线 ==========================
   reg          t_valid = 0, t_we = 0;
   reg  [15:0]  t_wdata = 0;
   reg  [7:0]   t_addr  = 0;
   wire         t_ready, t_done;
   wire [15:0]  t_rdata;
   wire         tx;

   uart_tx utx(
      .clk(clk), .rst(rst),
      .req_valid(t_valid), .req_we(t_we),
      .req_wdata(t_wdata), .req_addr(t_addr),
      .req_rdata(t_rdata),
      .req_done(t_done), .req_ready(t_ready),
      .tx(tx));

   //========================== uart_rx 及其总线 ==========================
   reg          r_valid = 0, r_we = 0;
   reg  [15:0]  r_wdata = 0;
   reg  [7:0]   r_addr  = 0;
   wire         r_ready, r_done;
   wire [15:0]  r_rdata;
   reg          rx = 1;                    // 空闲为高

   uart_rx urx(
      .clk(clk), .rst(rst),
      .req_valid(r_valid), .req_we(r_we),
      .req_wdata(r_wdata), .req_addr(r_addr),
      .req_rdata(r_rdata),
      .req_done(r_done), .req_ready(r_ready),
      .rx(rx));

   integer errs = 0, checks = 0, g;
   reg [8*2-1:0] op;                       // "WR" / "RD", 仅用于打印

   //==========================================================================
   // 常驻 TX 黑盒解码器
   //   只看端口 tx, 检测起始位下降沿 -> 半位对齐 -> 采 8 位(LSB 先) -> 停止位。
   //   完成一帧就 tx_frames++, 并记下数据与停止位电平。
   //   (常驻而非 fork, 避免与总线事务竞争共享变量)
   //==========================================================================
   localparam DS_IDLE = 2'd0, DS_HALF = 2'd1, DS_DATA = 2'd2, DS_STOP = 2'd3;

   reg [1:0]     ds = DS_IDLE;
   reg [15:0]    dcnt = 0;
   reg [2:0]     dbit = 0;
   reg [7:0]     dsh = 0;
   reg           tx_prev = 1;
   reg [7:0]     tx_dat = 0;
   reg           tx_stop = 1;
   integer       tx_frames = 0;

   always @(posedge clk) begin
      tx_prev <= tx;
      if (rst) begin
         ds <= DS_IDLE; dcnt <= 0; dbit <= 0; dsh <= 0;
      end else
        case (ds)
          DS_IDLE : if (tx_prev === 1'b1 && tx === 1'b0) begin
                       dcnt <= BIT/2 - 1;
                       ds   <= DS_HALF;
                    end
          DS_HALF : if (dcnt == 0) begin
                       dcnt <= BIT - 1;
                       ds   <= DS_DATA;
                    end else dcnt <= dcnt - 1;
          DS_DATA : if (dcnt == 0) begin
                       dsh[dbit] <= tx;              // 位中央采样
                       dbit      <= dbit + 1;
                       dcnt      <= BIT - 1;
                       if (dbit == 3'd7) ds <= DS_STOP;
                    end else dcnt <= dcnt - 1;
          DS_STOP : if (dcnt == 0) begin
                       tx_dat    <= dsh;
                       tx_stop   <= tx;              // 停止位电平
                       tx_frames <= tx_frames + 1;
                       ds        <= DS_IDLE;
                    end else dcnt <= dcnt - 1;
          default : ds <= DS_IDLE;
        endcase
   end

   //==========================================================================
   // 总线事务: 完整握手, 并断言 req_done 必须出现
   //==========================================================================
   task tx_xact(input        we,
                input [7:0]  a,
                input [15:0] d,
                output [15:0] rd,
                output        ok);
      integer n;
      begin
         rd = 16'hxxxx;  ok = 1'b1;
         op = we ? "WR" : "RD";
         n = 0;
         while (t_ready !== 1'b1 && n < TIMEOUT) begin @(posedge clk); n = n + 1; end
         if (t_ready !== 1'b1) begin
            $display("  [FAIL] TX %0s addr=%0d : req_ready 始终为 0", op, a);
            ok = 1'b0;
         end else begin
            @(posedge clk);
            t_addr = a;  t_wdata = d;  t_we = we;  t_valid = 1'b1;
            n = 0;
            while (t_done !== 1'b1 && n < TIMEOUT) begin @(posedge clk); n = n + 1; end
            if (t_done !== 1'b1) begin
               $display("  [FAIL] TX %0s addr=%0d data=%0d : 等了 %0d 周期 req_done 仍是 0 -> 主机会永久挂死",
                        op, a, d, n);
               ok = 1'b0;
            end else begin
               rd = t_rdata;
               @(posedge clk);
            end
            t_valid = 1'b0;
            @(posedge clk);
         end
         if (!ok) errs = errs + 1;
         checks = checks + 1;
      end
   endtask

   task rx_xact(input        we,
                input [7:0]  a,
                input [15:0] d,
                output [15:0] rd,
                output        ok);
      integer n;
      begin
         rd = 16'hxxxx;  ok = 1'b1;
         op = we ? "WR" : "RD";
         n = 0;
         while (r_ready !== 1'b1 && n < TIMEOUT) begin @(posedge clk); n = n + 1; end
         if (r_ready !== 1'b1) begin
            $display("  [FAIL] RX %0s addr=%0d : req_ready 始终为 0", op, a);
            ok = 1'b0;
         end else begin
            @(posedge clk);
            r_addr = a;  r_wdata = d;  r_we = we;  r_valid = 1'b1;
            n = 0;
            while (r_done !== 1'b1 && n < TIMEOUT) begin @(posedge clk); n = n + 1; end
            if (r_done !== 1'b1) begin
               $display("  [FAIL] RX %0s addr=%0d data=%0d : 等了 %0d 周期 req_done 仍是 0 -> 主机会永久挂死",
                        op, a, d, n);
               ok = 1'b0;
            end else begin
               rd = r_rdata;
               @(posedge clk);
            end
            r_valid = 1'b0;
            @(posedge clk);
         end
         if (!ok) errs = errs + 1;
         checks = checks + 1;
      end
   endtask

   //==========================================================================
   // RX 帧注入: 只驱动端口 rx
   //==========================================================================
   task rx_send(input [7:0] b);
      integer i;
      begin
         rx = 1'b0;                                 // 起始位
         repeat (BIT) @(posedge clk);
         for (i = 0; i < 8; i = i + 1) begin        // 数据位, LSB 先
            rx = b[i];
            repeat (BIT) @(posedge clk);
         end
         rx = 1'b1;                                 // 停止位
         repeat (BIT) @(posedge clk);
      end
   endtask

   //==========================================================================
   // 测试主流程
   //==========================================================================
   reg [15:0] rd, rd2;
   reg        ok, ok2;
   integer    n0;

   initial begin
      rst = 1;  #105;  rst = 0;  #5;

      //----------------------------------------------------------------------
      $display("");
      $display("=== 1. 总线握手协议: 每个访问都必须产生 req_done ===");
      //----------------------------------------------------------------------
      tx_xact(1'b1, 8'd2, RELOAD,   rd, ok);      // 写波特率重载值
      tx_xact(1'b1, 8'd0, 16'h0078, rd, ok);      // 写待发数据
      tx_xact(1'b0, 8'd0, 16'h0000, rd, ok);      // 读回数据
      if (ok && rd !== 16'h0078) begin
         $display("  [FAIL] TX 读 addr0 = 0x%04h, 期望 0x0078", rd);  errs = errs + 1;
      end
      tx_xact(1'b0, 8'd2, 16'h0000, rd, ok);      // 读回波特率
      if (ok && rd !== RELOAD) begin
         $display("  [FAIL] TX 读 addr2 = 0x%04h, 期望 0x%04h", rd, RELOAD);  errs = errs + 1;
      end
      // 未实现地址: 必须应答, 不能挂死 (历史回归点)
      tx_xact(1'b1, 8'd5, 16'h0000, rd, ok);
      tx_xact(1'b0, 8'd7, 16'h0000, rd, ok);

      rx_xact(1'b1, 8'd2, RELOAD,   rd, ok);      // 写波特率重载值
      rx_xact(1'b0, 8'd2, 16'h0000, rd, ok);      // 读回
      if (ok && rd !== RELOAD) begin
         $display("  [FAIL] RX 读 addr2 = 0x%04h, 期望 0x%04h", rd, RELOAD);  errs = errs + 1;
      end
      rx_xact(1'b1, 8'd5, 16'h0000, rd, ok);      // 未实现地址
      rx_xact(1'b0, 8'd7, 16'h0000, rd, ok);

      //----------------------------------------------------------------------
      $display("");
      $display("=== 2. TX 成帧: 仅从端口 tx 黑盒解码 (位周期 %0d clk) ===", BIT);
      //----------------------------------------------------------------------
      tx_xact(1'b1, 8'd0, 16'h00A5, rd, ok);      // 装填 0xA5
      n0 = tx_frames;
      tx_xact(1'b1, 8'd1, 16'd1, rd2, ok2);       // 启动发送 (阻塞到整帧发完)
      g = 0;
      while (tx_frames == n0 && g < TIMEOUT) begin @(posedge clk); g = g + 1; end
      if (tx_frames == n0) begin
         $display("  [FAIL] TX 启动后没有在端口 tx 上解出任何帧");  errs = errs + 1;
      end else begin
         $display("     解码: 数据 = 0x%02h, 停止位 = %b", tx_dat, tx_stop);
         if (tx_dat !== 8'hA5) begin
            $display("  [FAIL] TX 成帧内容 = 0x%02h, 期望 0x00A5", tx_dat);  errs = errs + 1;
         end
         if (tx_stop !== 1'b1) begin
            $display("  [FAIL] TX 停止位电平 = %b, 期望 1", tx_stop);  errs = errs + 1;
         end
      end
      checks = checks + 1;

      //----------------------------------------------------------------------
      $display("");
      $display("=== 3. RX 收帧: 仅从端口 rx 灌入, 再经总线读回 ===");
      //----------------------------------------------------------------------
      // 武装 (写 addr1=1) 是阻塞事务, 要等到收到整帧才结束, 所以必须并行注入
      fork
         rx_xact(1'b1, 8'd1, 16'd1, rd2, ok2);
         rx_send(8'h5A);
      join
      rx_xact(1'b0, 8'd3, 16'h0000, rd, ok);      // 读 addr3: {data_valid, 7'h0, data}
      $display("     读 addr3 = 0x%04h  (期望 0x805A = valid=1 + 0x5A)", rd);
      if (rd !== 16'h805A) begin
         $display("  [FAIL] RX 收到的字节不正确");  errs = errs + 1;
      end
      checks = checks + 1;

      //----------------------------------------------------------------------
      $display("");
      $display("=== 4. 已知限制探针 (只报告, 不计入失败) ===");
      $display("     RX 目前是单次触发: 每收一个字节都要重写 addr1=1 重新武装。");
      $display("     下面这一帧不重新武装, 所以预期被丢弃; RX 改为自由运行后本条会变。");
      //----------------------------------------------------------------------
      rx_send(8'hA5);                             // 未重新武装
      rx_xact(1'b0, 8'd3, 16'h0000, rd, ok);
      $display("     未重新武装后读 addr3 = 0x%04h  (当前预期 0x005A: valid=0, data 仍是旧值)",
               rd);

      //----------------------------------------------------------------------
      $display("");
      if (errs == 0) $display("###### proto-tb: PASS  (检查 %0d 项) ######", checks);
      else           $display("###### proto-tb: FAIL  (%0d 项失败 / %0d 项检查) ######",
                              errs, checks);
      $display("");
      if (errs != 0) $fatal;                      // 非零退出码, 便于脚本判断
      $finish;
   end

   // 全局看门狗: 任何地方卡住都不要无限挂住
   initial begin
      #WATCHDOG;
      $display("");
      $display("  [FAIL] proto-tb 全局超时 (%0d ns), 很可能有事务挂死", WATCHDOG);
      $display("###### proto-tb: FAIL (timeout) ######");
      $fatal;
   end

endmodule
