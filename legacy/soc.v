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
    input [4:0]	exti,
    output	gpio		//简单 GPIO: CPU 写 0x0001_0800 的 bit0
    );

   wire        nb_req_done, nb_req_ready, nb_req_valid, nb_req_we;
   wire [31:0] nb_req_addr, nb_req_rdata, nb_req_wdata;
   wire [3:0]  nb_req_byte_en;
   wire [7:0]  nb_irq_lines;
   wire        nb_intr;
   wire [7:0]  nb_uc1_rdata;
   wire [31:0] nb_isr_entry;
      
   cpu cu(
	  .clk(clk),
	  .rst(rst),
	  //内存接口
	  .req_done(nb_req_done),
	  .req_ready(nb_req_ready),
	  .req_valid(nb_req_valid),
	  .req_we(nb_req_we),
	  .req_addr(nb_req_addr),
	  .req_rdata_in(nb_req_rdata),
	  .req_wdata(nb_req_wdata),
	  .req_byte_en(nb_req_byte_en),
	  //中断接口
	  .intr(nb_intr),
	  .irq_lines(nb_irq_lines),
	  .isr_entry(nb_isr_entry)
	  );
   
   north_bridge nb(
		   .clk(clk),
		   .rst(rst),
		   .exti(exti),
		   .req_done(nb_req_done),
		   .req_ready(nb_req_ready),
		   .req_valid(nb_req_valid),
		   .req_rdata(nb_req_rdata),
		   .req_wdata(nb_req_wdata),
		   .req_addr(nb_req_addr),
		   .req_we(nb_req_we),
		   .req_byte_en(nb_req_byte_en),
		   .intr(nb_intr),
		   .isr_entry(nb_isr_entry),
		   .uc1_tx(usart1_tx),
		   .uc1_rx(usart1_rx),
		   .uc1_clk_in(usart1_clkin),
		   .uc1_clk_out(usart1_clkout),
		   .gpio(gpio)
		   );
   
endmodule
