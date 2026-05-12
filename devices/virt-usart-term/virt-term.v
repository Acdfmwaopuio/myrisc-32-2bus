module virt_term
(
 //主机的接口
 input	tx,clk,rst,
 output	rx
);

   //virt_term_tx vtt(.clk(clk), .rst(rst), .tx(rx));
   virt_term_rx vtr(.clk(clk), .rst(rst), .rx(tx));

   initial begin
      $display("必须在启动前按照下面的操作才能工作");
      $display("Terminal 1:  cat - > input_pipe");
      $display("Terminal 2:  cat output_pipe");
      $display("Echo TB 已启动");
   end
endmodule
