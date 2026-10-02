module uart_tx
  (
   input	     clk,rst,
		     req_valid, req_we,
   input [15:0]	     req_wdata,
   output reg [15:0] req_rdata,
   input [7:0]	     req_addr,
   output	     req_done, req_ready,
   output	     tx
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

   wire [15:0] data_buf = {6'b111111, data, 1'b0, 1'b1};
   
   always@(negedge clk)begin
      req_start <= 0;
      if(rst)begin
	 reload <= 0;
	 data <= 0;
	 status <= 0;
	 req_start <= 0;
	 req_rdata <= 0;
      end else
	case(status)
	  0: begin if(req_valid)
	    if(req_we)
	      case(req_addr) 
		// 我把请求启动和写入数据放在一起，
		// 是为了可以写入数据后使用寄存器的自增命令
		// 然后sw一次马上发起发送请求
		// 写入待发送数据
		0: begin data <= req_wdata[7:0]; status <= 10; end
		1: if(req_wdata == 1) 
		  begin status <= 1; req_start <= 1; end
		//写入波特率计数器重载值
		2: begin reload <= req_wdata; status <= 10; end
		default:status <= 10;
	      endcase // case (req_addr)
	    else 
	      case(req_addr)
		0:begin req_rdata <= data; status <= 10; end
		2:begin req_rdata <= reload; status <= 10; end
		default:status <= 10;
	      endcase // case (req_addr)
	  end
	      
	  1,2,3,4,5,6,7,8,9: if(baud_reload) status++;
	  10: if(!req_valid && baud_reload) status <= 0;
	  default: status <= 0;
	endcase // case (status)
   end // always@ (negedge clk)
   
   assign req_ready = status == 0;
   assign req_done = status == 10;
   
   assign tx = data_buf[status];
   
endmodule
