module virt_term 
  (
    input  clk, rst,
    input  rx,
    output tx
   );
   reg [7:0] tx_data_buffer, 
	     rx_data_buffer;
   reg [3:0] status;
   localparam st_ready = 0,
	      st_d0 = 1;
   
   //状态逻辑
   always@(posedge clk)
     ;
   
   //数据逻辑
   always@(negedge clk)
     ;
   
endmodule // virt_term
