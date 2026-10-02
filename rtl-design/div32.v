//=============================================================================
// div32.v -- 32 位恢复余数除法器（divident / divisor -> quotient + remainder）
//
// 时序约定（单沿化，2026-10-02）
// ---------------------------------------------------------------------------
//   和 mul32.v 同源的问题：原设计把一次迭代拆到两个半周期做：
//       posedge : pipline_temp1 = {test_rem - divisor, test_quo, 1'b1}
//                 pipline_temp2 = {test_rem,           test_quo, 1'b0}   算两种候选
//       negedge : rem_quot_temp = test_rem >= divisor ? temp1 : temp2     选一种收下
//   代价是模块里出现 negedge 触发器，开了 -D USE_MULDIV 后整板关键路径按
//   **半个周期**结算（40.55 -> 27.28 MHz，板上 27MHz 只剩 1% 余量）。
//
//   现在合并成**一个 posedge 块**：减 + 选 + 状态推进在同一拍做完，
//   pipline_temp1/2 退化成纯组合中间量 rem_after_sub / rem_after_keep
//   （顺带省掉 128 个 DFF），本模块不再有 negedge 触发器。迭代次数不变。
//
//   ⚠ 与 mul32.v 同样的两个求值细节：status 先推进、数据用推进后的 status；
//     数据块里的 is_compute 必须用 reg 现算，不能读 wire。见块内注释。
//=============================================================================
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

   //状态更新逻辑
   //经过缓存的请求：假如相邻的两次请求的两个参数完全相同，
   //例如：1: c = a / b; 2: d = a % b; 则在第二次直接复用现有的结果
   //  ⚠ ce=0 时必须冻住：`start` 是 `operate` 的组合函数，逻辑冻结拦不住它。
   always@(posedge clk)
     if(rst)begin
	reset;        // status = 0
	reset_data(); // 商/余数/操作数 = 0
     end
     else if(ce)begin

	// ---- 1) 下一个状态（用**本拍开始时**的 status）----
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

	// ---- 2) 数据更新（用**推进后**的 status）----
	//   原设计状态在 posedge 更新、数据在 negedge 更新，天然分成"先状态后
	//   数据"；合并到同一拍必须显式守住。尤其 stat_fin：结果是在"status 变成
	//   stat_fin 的那一拍"锁存的（下一拍才跳 stat_done）。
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
	       /*
		 恢复余数除法:
		 1 左移: 余数部分左移1位, quotient[31] 移入余数低位
		 2 余数高32位减去除数
		 3 若结果为负 -> 恢复 (加回除数), 商位为0
	       */
	       if(test_rem >= divisor) 
		 rem_quot_temp = rem_after_sub;
	       else rem_quot_temp = rem_after_keep;
	    end
	    else reset_data;
	endcase // case (status)

     end // else: !if(rst)
   
endmodule
