//=============================================================================
// rx-tb.v -- uart_rx 测试平台 (仿照 tx-tb.v)
//
//   uart_rx 现在要先 "主动进入监听状态"(写 addr1=1) 才会去等 rx 的下降沿,
//   抓到起始位后才开始按位采样。所以这里用两条独立总线:
//     先把 rx 置成监听 -> 空等一会儿(线上仍是空闲高) -> 再让 tx 开始发。
//   (如果两条总线合一, 写 addr1 会同时把 tx 启动, rx 只是晚一拍抓到边沿)
//
//   寄存器:
//     uart_tx: addr0=data        待发送字节
//              addr1=1           启动发送
//              addr2=reload      位周期 = reload + 1 个 clk
//     uart_rx: addr1=1           进入监听状态(等 rx==0)
//              addr2=reload      位周期 = reload + 1 个 clk
//              req_rdata         收到的字节
//=============================================================================
module tb;
   reg clk = 0, rst = 1;

   //---- tx 总线 ----
   reg         tx_valid = 0, tx_we = 0;
   reg  [15:0] tx_wdata = 0;
   reg  [7:0]  tx_addr  = 0;
   wire        tx_ready, tx_done, tx;

   //---- rx 总线 ----
   reg         rx_valid = 0, rx_we = 0;
   reg  [15:0] rx_wdata = 0;
   reg  [7:0]  rx_addr  = 0;
   wire        rx_ready, rx_done;
   wire [15:0]  rx_rdata;

   wire        rx = tx;                    // 回环: tx 直接接 rx

   uart_tx utx(
      .clk(clk), .rst(rst),
      .req_valid(tx_valid), .req_we(tx_we),
      .req_wdata(tx_wdata), .req_addr(tx_addr),
      .req_done(tx_done), .req_ready(tx_ready),
      .tx(tx)
   );

   uart_rx urx(
      .clk(clk), .rst(rst),
      .req_valid(rx_valid), .req_we(rx_we),
      .req_wdata(rx_wdata), .req_addr(rx_addr),
      .req_rdata(),
      .req_done(rx_done), .req_ready(rx_ready),
      .rx(rx)
   );
   assign rx_rdata = urx.data;
   
   always #5 clk = ~clk;

   // 一次 tx 总线写: 等空闲 -> 对齐 posedge 给出一拍 -> 跨过中间 negedge 再撤
   task tx_wr(input [7:0] a, input [15:0] d);
      begin
         wait (tx_ready);
         @(posedge clk);
         tx_addr = a; tx_wdata = d; tx_we = 1; tx_valid = 1;
         @(posedge clk);
         tx_we = 0; tx_valid = 0;
         @(posedge clk);
      end
   endtask

   // 一次 rx 总线写
   task rx_wr(input [7:0] a, input [15:0] d);
      begin
         wait (rx_ready);
         @(posedge clk);
         rx_addr = a; rx_wdata = d; rx_we = 1; rx_valid = 1;
         @(posedge clk);
         rx_we = 0; rx_valid = 0;
         @(posedge clk);
      end
   endtask

   initial begin
      $dumpfile("wave.vcd");
      $dumpvars(0, tb);

      rst = 1;
      #25;                    //复位保持过两次 negedge
      rst = 0;                //撤在 posedge 上, 不和 negedge 采样点打架
      #5;

      tx_wr(2, 16'd31);       //tx 波特率: 位周期 = reload + 1
      tx_wr(0, 16'h0078);     //待发送字节
      rx_wr(2, 16'd31);       //rx 波特率
      rx_wr(1, 16'd1);        //rx 主动进入监听状态 (等 rx==0)
      #400;                   //先监听一会儿, 此时线上仍是空闲高
      tx_wr(1, 16'd1);        //tx 启动发送 -> rx 抓到起始位下降沿

      #4000;                  //等一帧 
      $display("rx_data = 0x%02h   (expect 0x78)", rx_rdata);

      #100;
      $finish();
   end

   //看门狗: 万一 rx 卡住不要无限挂住
   initial begin
      #20000;
      $display("TIMEOUT: rx 超时, urx.status=%0d", urx.status);
      $finish();
   end
endmodule
