module fifo_32B
  (
    input	 clk, rst,
    input [7:0]	 wdata,
    input	 wr_en, 
		 rd_en,
    output [7:0] rdata,
    output	 full, empty
   );
   
   reg [7:0] mem [0:31];     // 存储体 32×8
   
   assign rdata = mem[0];
   
   reg [5:0] queue_term;//队尾指针,指向第一个空位
   
   assign empty = !queue_term;
   assign full = queue_term[5];

   wire [1:0] operate = {rd_en, wr_en};

   integer    i;
   always@(posedge clk)
     begin
	if(rst)begin
	   queue_term = 0;
	   for(i = 0; i < 32; i = i + 1)
	     mem[i] = 0;
	end
	else
	  case(operate)
	    default:;
	    
	    2'b01: //仅仅写入 
	      if(!full)begin 
		 mem[queue_term] = wdata;
		 queue_term++;
	      end
	    
	    2'b10: //仅仅读取
	      if(!empty)begin //读取
		 queue_term--;
		 for(i = 0; i < 32; i = i + 1)
		   if(i == 31)mem[i] = 0;
		   else mem[i] = mem[i+1];
	      end
	    
	    2'b11:begin //又读又写，先在队尾插入再把队列
	       if(!full)
		 begin //非满队列的情况
		    mem[queue_term] = wdata;
		    for(i = 0; i < 32; i = i + 1)
		      if(i == 31)mem[i] = 0;
		      else mem[i] = mem[i+1];
		 end else 
		 begin //队列满的情况
		    for(i = 0; i < 32; i = i + 1)
		      if(i == 31)mem[i] = wdata;
		      else mem[i] = mem[i+1];		  
		 end // else: !if(!full)
	    end // case: 2'b11
	    
	  endcase
     end
   
endmodule
