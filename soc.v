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

   wire        nb_req_done, nb_req_ready, nb_req_valid, nb_req_we;
   wire [31:0] nb_req_addr, nb_req_rdata, nb_req_wdata;
   wire [3:0]  nb_req_byte_en;
   wire [7:0]  nb_irq_lines;
   wire        nb_uc1_tx, nb_uc1_clk_out, nb_intr;
   wire [7:0]  nb_uc1_rdata;
   wire [31:0] nb_isr_entry;
   wire        nb_uc1_rx, nb_uc1_clk_in;
      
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
		   .isr_entry(nb_isr_entry)
		   );

   assign nb_uc1_rx = usart1_rx;
   assign usart1_tx = nb_uc1_tx;
   assign nb_uc1_clk_in = usart1_clkin;
   assign usart1_clkout = nb_uc1_clk_out;
   
   
endmodule
