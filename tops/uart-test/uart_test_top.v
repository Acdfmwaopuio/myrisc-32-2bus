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

`ifdef RELOAD_OVERRIDE
   localparam [15:0] RELOAD = `RELOAD_OVERRIDE;
`elsif CLK_13M5
   localparam [15:0] RELOAD = 16'd116;
`else
   localparam [15:0] RELOAD = 16'd233;
`endif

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

   /* Banner 字符表 (19 字节) */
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

   /* 握手总线: 一组信号, 用 sel_rx 选择发给 uart_tx 还是 uart_rx */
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
        // 发起当前事务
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
        // 本次事务完成, 迁移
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

   reg [24:0] hb = 25'd0;
   always@(posedge clk) hb <= hb + 25'd1;

   assign led0_n = ~hb[24];        // 心跳, 约 1.25 s 一周期
   assign led1_n = ~rst;           // 亮 = 复位脚为高
   assign led2_n = ~rx_tog;        // 每收/回显一个字节翻转

endmodule
