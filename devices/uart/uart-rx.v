module uart_rx
  (
   input	     clk,rst,
		     req_valid, req_we,
   input [15:0]	     req_wdata, 
   output reg [15:0] req_rdata,
   input [7:0]	     req_addr,
   output	     req_done, req_ready,
   input	     rx
   );

   reg [3:0] status;
   
   reg [15:0] reload;
   reg [15:0] baud_ctr;
   reg	      req_start;
   
   wire	      baud_reload = baud_ctr == 0;
   
   always@(posedge clk)
     if(rst) baud_ctr <= 0; 
     else if(baud_reload || req_start) baud_ctr <= reload;
     else baud_ctr--;
   
   reg [7:0] data;

   //两级同步防止毛刺的机制
   reg	     rx_d0 = 1'b1, rx_d1 = 1'b1;
   always@(posedge clk) begin 
      rx_d0 <= rx; rx_d1 <= rx_d0; end
   wire rx_s = rx_d1;
   
   //期待： {1'b1, data, 1'b0};
   reg [12:3] data_buf;

   wire	      wait_half = baud_ctr == (reload / 2);
   wire	      make_sample = baud_ctr == reload;
   reg	      data_valid;
   
   always@(negedge clk)begin
      req_start <= 0;
      if(rst)begin
	 reload <= 0; data <= 0; data_valid <= 0;
	 data_buf <= 0; status <= 0;
	 req_start <= 0; req_rdata <= 0;
      end else
	case(status)
	  0:if(req_valid) begin
	    if(req_we)begin
	       case(req_addr) //写
		 //进入等待状态
		 1: if(req_wdata == 1) status <= 1;
		 2: begin reload <= req_wdata; status <= 13; end
		 default:status <= 13;
	       endcase // case (req_addr)
	    end else
	      case(req_addr) //读取
		2: begin req_rdata <= reload; status <= 13; end
		3: begin req_rdata <= {data_valid, 7'h0, data};
		    data_valid <= 0; status <= 13; end //带上数据有效标志位
		   default:status <= 13;
	      endcase // case (req_addr)
	  end // if (req_valid)
	  	  
	 //等待rx_s==0
	  1: if(!rx_s) begin req_start <= 1; status <= 2;
	     data_valid <= 1; end
	  2: if(wait_half) begin req_start <= 1; status <= 3; end	  
	  3, 4,5,6,7,8,9,10,11, 12: //catch a frame
	    begin
	       if(make_sample) data_buf[status] <= rx_s;
	       if(baud_reload) status++;
	    end
	  13: begin
	     data <= data_buf[11:4];
	     if(!req_valid) status <= 0;
	  end
	  default: status <= 0;
	endcase // case (status)
   end // always@ (negedge clk)
   
   assign req_ready = status == 0;
   assign req_done = status == 13;
    
endmodule
