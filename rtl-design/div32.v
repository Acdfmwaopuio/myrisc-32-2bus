module divider_32 
(
 input wire	   clk,
		   rst,
		   ce,	 // 时钟使能（P3）：0 = 冻结
		   start, // 启动除法 (单周期脉冲)
 input wire [31:0] divident_in,	// 被除数
		   divisor_in, // 除数
 output reg [31:0] quotient,	// 商
		   remainder, // 余数
 output 	   done,	// 完成标志 (单周期脉冲)
 output		   div_by_zero	// 除零错误
);
   assign div_by_zero = !divisor_in;
   reg [5:0 ] status;
   reg [32:0] divisor, divident;
   reg [63:0] rem_quot_temp;
   parameter stat_ready = 0,
	     stat_start = stat_ready + 1,
	     stat_d0    = stat_start + 1,
	     stat_fin   = stat_d0 + 32,
	     stat_done = stat_fin + 1;
   
   wire	     is_compute = status >= stat_d0 && status < stat_fin;
   
   wire hit_cached = divident_in == divident && divisor_in == divisor;
   
   assign done = status == stat_done;
   
   task reset;
      begin
	 status = 0;
      end
   endtask
   
   //状态更新逻辑
   //经过缓存的请求：假如相邻的两次请求的两个参数完全相同，
   //例如：1: c = a / b; 2: d = a % b; 则在第二次直接复用现有的结果
   //  ⚠ ce=0 时必须冻住：`start` 是 `operate` 的组合函数，逻辑冻结拦不住它。
   always@(posedge clk)
     if(rst)reset;
     else if(ce)
       case(status)
	 stat_ready:
	   if(start)
	     if(hit_cached)
	       status = stat_done;
	     else if(!div_by_zero) 
	       status = stat_start;
	 
	 stat_start: status = stat_d0;
	 stat_fin: status++;
	 
	 stat_done: if(!start) status = stat_ready;
	 
	 default:
	   if(is_compute) status++;
	   else reset;
       endcase // case (status)

   task reset_data;
      begin
	 rem_quot_temp = 0;
	 divisor = 0;
	 divident = 0;
	 quotient = 0;
	 remainder = 0;
      end
   endtask // reset_data

   wire [31:0] test_rem = rem_quot_temp[62:31];
   wire [30:0] test_quo = rem_quot_temp[30: 0];

   //流水线寄存器，防止时序竞争
   reg [63:0]  pipline_temp1,
	       pipline_temp2;

   always@(posedge clk)begin
      if (!ce) begin
	 // 冻结：保持
      end else if(is_compute || status < stat_done)begin
	 pipline_temp1 = {(test_rem - divisor), test_quo, 1'b1};
	 pipline_temp2 = {test_rem, test_quo, 1'b0};
      end else begin
	 pipline_temp1 = 0;
	 pipline_temp2 = 0;
      end 
   end
      
   //数据更新逻辑
   always@(negedge clk)
     if(rst) reset_data;
     else if(ce)
       case(status)
	 stat_ready:
	   if(start)
	     if(!hit_cached) reset_data;
	 stat_start:	   
	   begin
	      rem_quot_temp = {32'h0, divident_in};
	      divisor  = divisor_in;
	      divident = divident_in;
	   end
	 stat_fin:
	   begin
	      remainder = rem_quot_temp[63:32];
	      quotient  = rem_quot_temp[31: 0];
	   end
	 stat_done: ;
	 //if(!start) reset_data;
	 default:
	   if(is_compute)begin //判断工作区域
	      /*
               恢复余数除法:
               1 左移: 余数部分左移1位, quotient[31] 移入余数低位
               2 余数高32位减去除数
               3 若结果为负 -> 恢复 (加回除数), 商位为0
	      */
	      if(test_rem >= divisor) 
		rem_quot_temp = pipline_temp1;
	      else rem_quot_temp = pipline_temp2;
	   end
	   else reset_data;
       endcase // case (status)
   
endmodule
