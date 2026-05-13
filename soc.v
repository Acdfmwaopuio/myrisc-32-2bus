module myrisc32_soc#
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
    input	clk,rst,
    output	usart1_tx, usart1_clkout,
    input	usart1_rx, usart1_clkin,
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
	  .req_rdata_in(nb.req_rdata),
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

   assign nb.uc1.rx = usart1_rx;
   assign usart1_tx = nb.uc1.tx;
   assign nb.uc1.clk_in = usart1_clkin;
   assign usart1_clkout = nb.uc1.clk_out;
   
   
endmodule
