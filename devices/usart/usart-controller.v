module usart_ctrl
  (
   //base control
    input	 clk,rst,
   //mem  
    input	 req_we, req_valid,
    input [7:0]	 req_wdata,
    output [7:0] req_rdata,
    input [7:0]	 req_addr,
    output	 req_ready, req_done,
   //usart
    output	 tx,
    input	 rx,
    output	 rx_req,
		 tx_ready,
   //主/从 I/O
    input	 clk_in,
    output	 clk_out
  );
   reg clk_sw;
   reg status;
   localparam st_ready = 0, st_done = 1;
   
   wire sel_ctrl = req_addr == 8'h0;
   wire sel_reg  = req_addr == 8'h1;
   
   always@(posedge clk)begin
      if(rst)begin
	 clk_sw = 0;
	 status = 0;
      end else       
	case(status)
	  st_ready: 
	    if(sel_reg && req_valid)begin
	       if(req_we)clk_sw = req_wdata[0];
	       status = st_done;
	    end
	  st_done:
	    if(!req_valid) status = st_ready;
	endcase
   end // always@ (posedge clk)

   
   assign req_ready = sel_ctrl && req_we ? utx.req_ready :
		      sel_ctrl && !req_we ? urx.req_ready :
		      status == st_ready;

   assign req_done = sel_ctrl && req_we ? utx.req_done :
		     sel_ctrl && !req_we ? urx.req_done  :
		     status == st_done;

   assign req_rdata = sel_ctrl && !req_we ? urx.req_rdata :
		      sel_reg  && !req_we ? 
		      {2'b0, 
		       rx_req, urx.req_done, urx.req_ready,
		       utx.req_done, utx.req_ready, clk_sw} :
		      0;		      

   usart_tx utx(.clk(clk),
		.rst(rst),
		.req_we(req_we),
		.req_valid(req_valid && req_we),
		.req_wdata(req_wdata),
		.clk_out(clk_out),
		.tx(tx),
		.req_ready(tx_ready)
		);
   
   usart_rx urx(.rst(rst),
		.internal_clk(clk),
		.external_clk(clk_in),
		.req_we(req_we),
		.req_valid(req_valid && !req_we),
		.clk_sw(clk_sw),
		.rx(rx),
		.rx_req(rx_req)
		);
   
endmodule
