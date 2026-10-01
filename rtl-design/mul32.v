module multiplier_32 
(
 input wire	   clk,
		   rst,
		   ce,	 // 时钟使能（P3）：0 = 冻结
		   start, // 启动乘法 (单周期脉冲)
 input wire [31:0] multiplicand_in, // 被乘数
		   multiplier_in,	// 乘数
 output reg [31:0] product_low,	// 积低 32 位
		   product_high, // 积高 32 位
 output 	   done		// 完成标志 (单周期脉冲)
);
   
   reg [5:0 ] status;
   reg [31:0] multiplicand, multiplier;
   reg [63:0] product;
   parameter stat_ready = 0,
	     stat_start = stat_ready + 1,
	     stat_d0    = stat_start + 1,
	     stat_fin   = stat_d0 + 32,
	     stat_done = stat_fin + 1;
   wire	     is_compute = status > stat_start && status < stat_fin;

   //缓存上次运算的结果
   wire	     hit_cached = multiplicand_in == multiplicand && 
	     multiplier_in == multiplier;
   
   assign done = status == stat_done;
   
   task reset;
      begin
	 status = 0;
      end
   endtask
   
   //下一个状态
   //  ⚠ ce=0 时必须冻住：`start` 是 `operate` 的组合函数，逻辑冻结拦不住它，
   //    只有把内部状态压住才是真的停（doc §3.1b 说的就是这两块）。
   always@(posedge clk)
     if(rst)reset;
     else if(ce)
       case(status)
	 stat_ready: 
	   if(start)
	     if(hit_cached) status = stat_done;
	     else status = stat_start;
	 
	 stat_start: status = stat_d0;
	 stat_fin: status = stat_done;
	 
	 stat_done: if(!start) status = stat_ready;
	 
	 default:
	   if(is_compute) status++;
	   else reset;
       endcase // case (status)

   task reset_data;
      begin
	 product = 0;
	 product_low = 0;
	 product_high = 0;
	 multiplicand = 0;
	 multiplier = 0;
      end
   endtask // reset_data

   wire [31:0] prod_hi = product[63:32];
   wire [31:0] prod_lo = product[31: 0];

   //流水线寄存器：本次迭代的加法结果
   reg [63:0]  pipline_add;

   always@(posedge clk)begin
      if (!ce) begin
	 // 冻结：保持
      end else if(is_compute || status == stat_start
	 )begin
	 // 当乘数最低位为 1 时，把被乘数加到高 32 位
	 pipline_add = {prod_hi + multiplicand, prod_lo};
      end else begin
	 pipline_add = 0;
      end 
   end

   //数据逻辑
   always@(negedge clk)
     if(rst) 
       reset_data();
     else if(ce)
       case(status)
	 stat_ready:
	   if(start)
	     if(!hit_cached)	
	       reset_data();
	 stat_start:begin
	    multiplier = multiplier_in;
	    multiplicand = multiplicand_in;
	    product = {32'h0, multiplier_in};
	 end
	 stat_fin:
	   begin
	      product_low  = product[31: 0];
	      product_high = product[63:32];
	   end
	 stat_done:;
	 	 
	 default:
	   if(is_compute)begin
	      /*
		移位加法乘法:
		1 看乘数最低位 product[0]
		2 如果为 1: 将被乘数加到高 32 位，再右移 1 位
		3 如果为 0: 直接右移 1 位
		4 重复 32 次
	      */
	      if(product[0]) // LSB=1，加被乘数
		product = pipline_add >> 1;
	      else        // LSB=0，直接右移
		product = product >> 1;
	   end
	   else reset_data;
       endcase // case (status)
   
endmodule
