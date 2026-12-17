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

   //恢复余数除法的两条候选结果 —— 原来是 pipline_temp1/2 两个流水寄存器，
   //单沿化后是纯组合中间量，不再需要保存。
   wire [63:0] rem_after_sub  = {test_rem - divisor, test_quo, 1'b1}; // 够减：留下商位 1
   wire [63:0] rem_after_keep = {test_rem,           test_quo, 1'b0}; // 不够减：恢复，商位 0

   always@(posedge clk)
     if(rst)begin
	reset;        // status = 0
	reset_data(); // 商/余数/操作数 = 0
     end
     else if(ce)begin

	// 1) 下一个状态（用**本拍开始时**的 status）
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

	case(status)
	  stat_ready:
	    if(start)
	      if(!hit_cached) reset_data();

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
	    //   ⚠ 不能读 is_compute 那个 wire：status 刚在本块里被阻塞赋值改过，
	    //     wire 要等下一个 delta 才更新 —— 仿真拿旧值、综合按新值，
	    //     两边就对不上。用 reg 现算。
	    if(status >= stat_d0 && status < stat_fin)begin //判断工作区域
	       if(test_rem >= divisor) 
		 rem_quot_temp = rem_after_sub;
	       else rem_quot_temp = rem_after_keep;
	    end
	    else reset_data;
	endcase // case (status)

     end // else: !if(rst)
   
endmodule
