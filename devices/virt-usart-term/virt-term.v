module virt_term
(
 //主机的接口
 input	tx,clk,rst,
 output	rx
);

   virt_term_tx vtt(.clk(clk), .rst(rst), .tx(rx));
   virt_term_rx vtr(.clk(clk), .rst(rst), .rx(tx));

   initial begin
      $display("虚拟终端已启动（VPI 非阻塞模式）");
      $display("  输入: echo 'text' >> /tmp/virt_term_in");
      $display("  输出: tail -f /tmp/virt_term_out");
   end
endmodule
