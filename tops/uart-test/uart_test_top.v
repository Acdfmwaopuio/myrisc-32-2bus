// Tang Nano 20K 板级顶层 —— devices/uart (uart_tx / uart_rx) 上板验证外壳
//
// 为什么需要这个外壳
// ------------------
//   devices/uart/uart-tx.v 与 uart-rx.v 都是挂在握手总线上的从机, 而板上没有
//   CPU 去驱动它们。这个顶层用一个极小的总线定序器代替 CPU, 做两件事:
//
//     1. 上电后发一行 banner                       -> 验证 TX 通路 + 波特率
//     2. 武装 RX -> 收一字节 -> 原样回显, 然后循环  -> 验证 RX 通路 + RX->TX 全环路
//
//   所以上板后: 先应看到 "MyRISC-32 UART OK", 然后往串口发一个字节就应原样收到。
//
// 重要: devices/uart 的 RX 目前是"单次触发"—— 每收一个字节都要重写 addr1=1
//   重新武装。本外壳的节奏正好是"武装 -> 收一个 -> 回显一个 -> 再武装", 所以
//   能跑通, 但主机必须"发一个等一个", 不能连发 (连发的第二个字节会被丢弃)。
//   这与 host_test.py 的实现一致。
//
// 引脚 (Tang Nano 20K)
// --------------------
//   clk       pin 4    27 MHz 晶振
//   rst       pin 88   按键, 按下为高 (板上有下拉)。88 是官方例程验证过的脚;
//                      最初用 87, 上板后被反复复位, 见 uart_test.cst
//   uart_rx   pin 70   调试器 -> FPGA
//   uart_tx   pin 69   FPGA -> 调试器
//   led0_n    pin 15   心跳, 约 1.25 s 一个周期 (证明时钟在跑)
//   led1_n    pin 16   直接显示 rst 脚电平 (诊断: 正常常灭, 在闪就是引脚不稳)
//   led2_n    pin 17   每收/回显一个字节翻转一次
//   三个 LED 都是低电平点亮
//
// 用法
// ----
//   cd tops/uart-test && make && make just_run
//   python3 host_test.py --port /dev/ttyUSB1       (见同目录 host_test.py)
//
// 要按 13.5 MHz 算波特率: make extra_flags="-D CLK_13M5"
// 要自定义分频值:         make extra_flags="-D RELOAD_OVERRIDE=233"
`timescale 1ns/1ps
module uart_test_top
  (
   input  clk,
   input  rst,
   input  uart_rx,
   output uart_tx,
   output led0_n,
   output led1_n,
   output led2_n
   );

   //========================================================================
   // 波特率: devices/uart 的位周期 = reload + 1 个 clk
   //   27   MHz / 234 = 115384.6 baud  (+0.16%)
   //   13.5 MHz / 117 = 115384.6 baud  (+0.16%)
   //========================================================================
`ifdef RELOAD_OVERRIDE
   localparam [15:0] RELOAD = `RELOAD_OVERRIDE;
`elsif CLK_13M5
   localparam [15:0] RELOAD = 16'd116;
`else
   localparam [15:0] RELOAD = 16'd233;
`endif

   //========================================================================
   // 复位
   //
   //   rst 按键 (高有效) 先过约 37 ms 去抖, 再和上电计数器或起来。
   //   去抖是必要的: 引脚上任何高频干扰都累计不出有效电平, 因此"引脚抖动 ->
   //   反复复位 -> 反复发 banner"这条路径被彻底切断。LED1 直接显示原始 rst
   //   电平, 上板时肉眼就能判断这个脚到底稳不稳。
   //
   //   (最初 rst 接的是 pin 87, 上板后观察到外壳被反复复位; 官方已在板上跑通
   //    的 cst 用的是 pin 88, 见 uart_test.cst 里的说明。)
   //========================================================================
   localparam [19:0] DB_MAX = 20'd1_000_000;   // 27 MHz 下约 37 ms

   reg [19:0] db_cnt = 20'd0;
   reg        rst_db = 1'b0;

   always@(posedge clk)
     if(rst != rst_db) begin
        if(db_cnt == DB_MAX) begin
           rst_db <= rst;
           db_cnt <= 20'd0;
        end else
           db_cnt <= db_cnt + 20'd1;
     end else
        db_cnt <= 20'd0;

   // 上电复位: 约 256 拍后释放
   reg [7:0] rst_cnt = 8'hFF;
   always@(posedge clk)
     if(rst_cnt != 8'h00) rst_cnt <= rst_cnt - 8'h1;

   wire rst_hi = rst_db | (rst_cnt != 8'h00);

   //========================================================================
   // Banner 字符表 (19 字节)
   //========================================================================
   localparam BANNER_LEN = 19;

   function [7:0] banner_byte;
      input [4:0] i;
      begin
         case(i)
           5'd0 : banner_byte = "M";
           5'd1 : banner_byte = "y";
           5'd2 : banner_byte = "R";
           5'd3 : banner_byte = "I";
           5'd4 : banner_byte = "S";
           5'd5 : banner_byte = "C";
           5'd6 : banner_byte = "-";
           5'd7 : banner_byte = "3";
           5'd8 : banner_byte = "2";
           5'd9 : banner_byte = " ";
           5'd10: banner_byte = "U";
           5'd11: banner_byte = "A";
           5'd12: banner_byte = "R";
           5'd13: banner_byte = "T";
           5'd14: banner_byte = " ";
           5'd15: banner_byte = "O";
           5'd16: banner_byte = "K";
           5'd17: banner_byte = 8'h0D;   // \r
           5'd18: banner_byte = 8'h0A;   // \n
           default: banner_byte = 8'h00;
         endcase
      end
   endfunction

   //========================================================================
   // 握手总线: 一组信号, 用 sel_rx 选择发给 uart_tx 还是 uart_rx
   //========================================================================
   reg         sel_rx;
   reg         req_valid, req_we;
   reg  [15:0] req_wdata;
   reg  [7:0]  req_addr;

   wire        tx_ready, tx_done;
   wire [15:0] tx_rdata;
   wire        rx_ready, rx_done;
   wire [15:0] rx_rdata;

   // 从机侧的 req_ready 只在被选中时才有意义
   wire        req_ready = sel_rx ? rx_ready : tx_ready;
   wire        req_done  = sel_rx ? rx_done  : tx_done;

   uart_tx utx
     (
      .clk(clk), .rst(rst_hi),
      .req_valid(req_valid && !sel_rx), .req_we(req_we),
      .req_wdata(req_wdata), .req_addr(req_addr),
      .req_rdata(tx_rdata),
      .req_done(tx_done), .req_ready(tx_ready),
      .tx(uart_tx)
      );

   uart_rx urx
     (
      .clk(clk), .rst(rst_hi),
      .req_valid(req_valid && sel_rx), .req_we(req_we),
      .req_wdata(req_wdata), .req_addr(req_addr),
      .req_rdata(rx_rdata),
      .req_done(rx_done), .req_ready(rx_ready),
      .rx(uart_rx)
      );

   //========================================================================
   // 总线定序器: 等 ready -> 拉 valid -> 等 done -> 记数据 -> 撤 valid
   //
   // devices/uart 的每个事务都会自己完成, 包括 RX 的武装事务 —— 它要等到收完
   // 一整帧才 done。这正好被当作"等一个字节"的原语, 不需要任何轮询。
   //========================================================================
   localparam BS_IDLE = 2'd0, BS_WAIT = 2'd1, BS_DROP = 2'd2;

   reg [1:0]  bs;
   reg        issue;         // 电平: 本次事务请求, 保持到完成
   reg        x_done;        // 一拍脉冲: 当前事务完成
   reg [15:0] x_rdata;

   always@(posedge clk)
     if(rst_hi) begin
        bs        <= BS_IDLE;
        req_valid <= 1'b0;
        x_done    <= 1'b0;
        x_rdata   <= 16'h0000;
     end else begin
        x_done <= 1'b0;                    // 默认是脉冲
        case(bs)
          BS_IDLE : if(issue && req_ready) begin
                       req_valid <= 1'b1;
                       bs        <= BS_WAIT;
                    end
          BS_WAIT : if(req_done) begin
                       x_rdata   <= sel_rx ? rx_rdata : tx_rdata;
                       req_valid <= 1'b0;
                       x_done    <= 1'b1;
                       bs        <= BS_DROP;
                    end
          BS_DROP : bs <= BS_IDLE;         // 让 req_valid 至少低一拍
          default : bs <= BS_IDLE;
        endcase
     end

   //========================================================================
   // 协议定序器: 每个状态发起一次总线事务
   //   !p_wait 时设置本次事务并抬起 issue; p_wait 时等 x_done 再迁移
   //========================================================================
   localparam P_TXBAUD  = 3'd0,   // 写 uart_tx addr2 = RELOAD
              P_RXBAUD  = 3'd1,   // 写 uart_rx addr2 = RELOAD
              P_BN_DATA = 3'd2,   // 写 uart_tx addr0 = banner[i]
              P_BN_SEND = 3'd3,   // 写 uart_tx addr1 = 1   (阻塞到整帧发完)
              P_ARM     = 3'd4,   // 写 uart_rx addr1 = 1   (阻塞到收到一整帧)
              P_RD      = 3'd5,   // 读 uart_rx addr3
              P_ECHO_W  = 3'd6,   // 写 uart_tx addr0 = 收到的字节
              P_ECHO_S  = 3'd7;   // 写 uart_tx addr1 = 1

   reg [2:0]  pst;
   reg        p_wait;
   reg [4:0]  bidx;
   reg [7:0]  rx_byte;
   reg        rx_tog;

   always@(posedge clk)
     if(rst_hi) begin
        pst       <= P_TXBAUD;
        p_wait    <= 1'b0;
        issue     <= 1'b0;
        bidx      <= 5'd0;
        rx_byte   <= 8'h00;
        rx_tog    <= 1'b0;
        sel_rx    <= 1'b0;
        req_we    <= 1'b1;
        req_addr  <= 8'h00;
        req_wdata <= 16'h0000;
     end
     else if(!p_wait) begin
        //---------------- 发起当前事务 ----------------
        issue <= 1'b1;
        case(pst)
          P_TXBAUD : begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd2; req_wdata<=RELOAD; end
          P_RXBAUD : begin sel_rx<=1'b1; req_we<=1'b1; req_addr<=8'd2; req_wdata<=RELOAD; end
          P_BN_DATA: begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd0;
                           req_wdata <= {8'h00, banner_byte(bidx)}; end
          P_BN_SEND: begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd1; req_wdata<=16'd1; end
          P_ARM    : begin sel_rx<=1'b1; req_we<=1'b1; req_addr<=8'd1; req_wdata<=16'd1; end
          P_RD     : begin sel_rx<=1'b1; req_we<=1'b0; req_addr<=8'd3; end
          P_ECHO_W : begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd0;
                           req_wdata <= {8'h00, rx_byte}; end
          P_ECHO_S : begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd1; req_wdata<=16'd1; end
          default  : begin sel_rx<=1'b0; req_we<=1'b1; req_addr<=8'd2; req_wdata<=RELOAD; end
        endcase
        p_wait <= 1'b1;
     end
     else if(x_done) begin
        //---------------- 本次事务完成, 迁移 ----------------
        issue  <= 1'b0;
        p_wait <= 1'b0;
        case(pst)
          P_TXBAUD : pst <= P_RXBAUD;
          P_RXBAUD : begin pst <= P_BN_DATA; bidx <= 5'd0; end
          P_BN_DATA: pst <= P_BN_SEND;
          P_BN_SEND: if(bidx == BANNER_LEN-1) pst <= P_ARM;
                     else begin bidx <= bidx + 5'd1; pst <= P_BN_DATA; end
          P_ARM    : pst <= P_RD;
          P_RD     : begin rx_byte <= x_rdata[7:0]; rx_tog <= ~rx_tog; pst <= P_ECHO_W; end
          P_ECHO_W : pst <= P_ECHO_S;
          P_ECHO_S : pst <= P_ARM;
          default  : pst <= P_TXBAUD;
        endcase
     end

   //========================================================================
   // 状态 LED (低电平点亮)
   //   led0 = 心跳          -> 时钟在跑
   //   led1 = 原始 rst 电平 -> 诊断用: 正常应常灭; 若在闪说明复位脚不稳
   //   led2 = rx_tog        -> 每收/回显一个字节翻转
   //========================================================================
   reg [24:0] hb = 25'd0;
   always@(posedge clk) hb <= hb + 25'd1;

   assign led0_n = ~hb[24];        // 心跳, 约 1.25 s 一周期
   assign led1_n = ~rst;           // 亮 = 复位脚为高
   assign led2_n = ~rx_tog;        // 每收/回显一个字节翻转

endmodule
