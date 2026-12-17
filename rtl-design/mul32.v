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

   wire [32:0] hi_sum     = {1'b0, prod_hi} + {1'b0, multiplicand};
   wire [64:0] add_result = {hi_sum, prod_lo};

   //  ⚠ ce=0 时必须冻住：`start` 是 `operate` 的组合函数，逻辑冻结拦不住它，
   //    只有把内部状态压住才是真的停（doc §3.1b 说的就是这两块）。
   always@(posedge clk)
     if(rst)begin
	reset;        // status = 0
	reset_data(); // product / 积高低位 / 操作数 = 0
     end
     else if(ce)begin

	// 1) 下一个状态（用**本拍开始时**的 status）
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
	    if(status > stat_start && status < stat_fin)begin
	       if(product[0]) // LSB=1，加被乘数
		 product = add_result >> 1;
	       else        // LSB=0，直接右移
		 product = product >> 1;
	    end
	    else reset_data;
	endcase // case (status)

     end // else: !if(rst)
   
endmodule
