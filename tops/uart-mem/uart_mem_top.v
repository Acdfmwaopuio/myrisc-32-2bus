`timescale 1ns/1ps
module uart_mem_top
  #(
    parameter [15:0] RELOAD = 16'd233,        // 位周期 = RELOAD+1
    parameter [19:0] DB_MAX = 20'd1_000_000   // 27 MHz 下约 37 ms
    )
  (
   input  clk,
   input  rst,
   input  uart_rx,
   output uart_tx,
   output led0_n,
   output led1_n,
   output led2_n
   );

   /* 复位: 引脚去抖 + 上电计数器（与 tops/uart-test/uart_test_top.v 同一套） */
   reg [19:0] db_cnt = 20'd0;
   reg        rst_db = 1'b0;

   always@(posedge clk)
     if (rst != rst_db) begin
        if (db_cnt == DB_MAX) begin
           rst_db <= rst;
           db_cnt <= 20'd0;
        end else
           db_cnt <= db_cnt + 20'd1;
     end else
        db_cnt <= 20'd0;

   reg [7:0] rst_cnt = 8'hFF;
   always@(posedge clk)
     if (rst_cnt != 8'h00) rst_cnt <= rst_cnt - 8'h1;

   wire rst_hi = rst_db | (rst_cnt != 8'h00);

   /* 调试器本体 + 内存 */
   wire        mem_valid, mem_we;
   wire [31:0] mem_addr, mem_wdata, mem_rdata;
   wire [3:0]  mem_byte_en;
   wire        mem_ready, mem_done;
   wire        rx_tog;

   uart_mem_core #(.RELOAD(RELOAD)) core
     (
      .clk(clk), .rst(rst_hi),
      .uart_rx(uart_rx), .uart_tx(uart_tx),
      .mem_valid(mem_valid), .mem_we(mem_we),
      .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_byte_en(mem_byte_en),
      .mem_rdata(mem_rdata), .mem_ready(mem_ready), .mem_done(mem_done),
      .rx_tog(rx_tog)
      );

   // 注意: hsb_ram 的 status 没有复位端, 靠上电后的第一个 negedge 从 X 落回
   //       st_ready；仿真里复位期间就会自愈, 所以顶层复位必须够长（rst_cnt）。
   hsb_ram mem
     (
      .clk(clk), .rst(rst_hi),
      .req_valid(mem_valid), .req_we(mem_we),
      .req_addr(mem_addr), .req_wdata(mem_wdata), .req_byte_en(mem_byte_en),
      .req_rdata(mem_rdata), .req_ready(mem_ready), .req_done(mem_done)
      );

   /* LED（低电平点亮） */
   reg [24:0] hb = 25'd0;
   always@(posedge clk) hb <= rst_hi ? 0 : hb + 25'd1;

   assign led0_n = ~hb[24];
   assign led1_n = ~rst;
   assign led2_n = ~rx_tog;

endmodule
