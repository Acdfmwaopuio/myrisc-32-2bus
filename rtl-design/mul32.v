//=============================================================================
// mul32.v -- 32x32 移位加乘法器（multiplicand x multiplier -> 64 位积）
//
// 时序约定（单沿化，2026-10-02）
// ---------------------------------------------------------------------------
//   原设计把一次移位加迭代拆到**两个半周期**做：
//       posedge : pipline_add = {prod_hi + multiplicand, prod_lo}   算加法
//       negedge : product     = pipline_add >> 1                    收结果
//   两块都用阻塞赋值，靠两个边沿把一个迭代切成两段 —— 这是主动拿两个半周期
//   换每级逻辑深度的做法。代价是模块里出现 negedge 触发器：开了 -D USE_MULDIV
//   之后，整板关键路径就落在
//       soc.cu.alu_res_DFFE_Q_20.Q (posedge) -> soc.cu.au.mtpl_unit.product_high_*.CE (negedge)
//   上，nextpnr 只能按**半个周期**结算，整板 fmax 从 40.55 掉到 27.28 MHz
//   （板上 27 MHz 只剩 1% 余量）。
//
//   现在合并成**一个 posedge 块**：加法 + 移位 + 状态推进在同一拍做完，
//   `pipline_add` 退化成纯组合中间量 add_result（顺带省掉 64 个 DFF），
//   本模块不再有任何 negedge 触发器。迭代次数不变（仍 32 拍），每拍逻辑变深，
//   但时序预算从半个周期变成一个整周期。
//
//   ⚠ 合并时两个求值细节必须守住，见块内注释：
//     1) status 先推进、数据再用**推进后**的 status（原设计靠两个边沿天然分开）；
//     2) 数据块里的 is_compute 必须用 reg `status` 现算，不能读 wire。
//=============================================================================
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

   //本次迭代的加法结果（当乘数最低位为 1 时，把被乘数加到高 32 位）。
   //原设计把它存进 pipline_add 跨半周期传递；单沿化后就是个纯组合中间量。
   wire [63:0] add_result = {prod_hi + multiplicand, prod_lo};

   //  ⚠ ce=0 时必须冻住：`start` 是 `operate` 的组合函数，逻辑冻结拦不住它，
   //    只有把内部状态压住才是真的停（doc §3.1b 说的就是这两块）。
   always@(posedge clk)
     if(rst)begin
	reset;        // status = 0
	reset_data(); // product / 积高低位 / 操作数 = 0
     end
     else if(ce)begin

	// ---- 1) 下一个状态（用**本拍开始时**的 status）----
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

	// ---- 2) 数据更新（用**推进后**的 status）----
	//   原设计状态在 posedge 更新、数据在 negedge 更新，靠两个边沿天然分成
	//   "先状态后数据"；合并到同一拍后必须显式守住这个顺序。尤其 stat_fin：
	//   结果是在"status 变成 stat_fin 的那一拍"锁存的（下一拍才跳 stat_done）。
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
	    //   ⚠ 这里不能读 is_compute 那个 wire：status 刚在本块里被阻塞赋值改过，
	    //     而 wire 要靠连续赋值在下一个 delta 才更新 —— 仿真会拿到旧值、
	    //     综合会按新值建逻辑，两边就对不上了。用 reg 现算，阻塞赋值是
	    //     立刻可见的。
	    if(status > stat_start && status < stat_fin)begin
	       /*
		 移位加法乘法:
		 1 看乘数最低位 product[0]
		 2 如果为 1: 将被乘数加到高 32 位，再右移 1 位
		 3 如果为 0: 直接右移 1 位
		 4 重复 32 次
	       */
	       if(product[0]) // LSB=1，加被乘数
		 product = add_result >> 1;
	       else        // LSB=0，直接右移
		 product = product >> 1;
	    end
	    else reset_data;
	endcase // case (status)

     end // else: !if(rst)
   
endmodule
