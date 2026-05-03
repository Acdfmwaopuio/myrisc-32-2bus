module myrisc32_soc#
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
    input	clk,rst,
		usart1_tx,
		usart1_rx,
    input [4:0]	exti
    );
      
   cpu cu(
	  .clk(clk),
	  .rst(rst),
	  //内存接口
	  .req_done(nb.req_done),
	  .req_ready(nb.req_ready),
	  .req_valid(nb.req_valid),
	  .req_we(nb.req_we),
	  .req_addr(nb.req_addr),
	  .req_rdata(nb.req_rdata),
	  .req_wdata(nb.req_wdata),
	  .req_byte_en(nb.req_byte_en),
	  //中断接口
	  .intr(nb.intr),
	  .irq_lines(nb.irq_lines),
	  .isr_entry(nb.isr_entry)
	  );
   
   north_bridge nb(
		   .clk(clk),
		   .rst(rst),
		   .exti(exti)
		   );
   
endmodule
