module alu 
  (
   input	 clk, rst,
   input	 ce,	     // 时钟使能（P3）：透给乘除法单元，本级没有状态
   input [3:0]	 operate,    // 操作码（4 bit；2026-10-18 从 5 bit 收回）
   input [31:0]	 param_in_1, // 第一个操作数
   input [31:0]	 param_in_2, // 第二个操作数
   output [31:0] result,     // 输出结果
   output	 RZF,	     //result 0 flag
		 PQF, //parameters equal flag
		 GTF, //p1 > p2
		 LTF, //p1 < p2
		 GQF, //p1 >= p2
		 LQF, //p1 <= p2
		 done //for div/mul/rem operate	  
   );   
   
   // 操作码定义（4 bit，16 个码全用满）
   //   2026-10 曾把控制字 bit12 回收成 operate[4]、扩到 32 个码来实现
   //   SEXT8/SEXT16；结果 ALU 结果选择器从 16:1 变 32:1，多出一层
   //   MUX2_LUT8 级联，放置器在 71% LUT4 下摆不下（2026-10-18 的 pnr ERROR）。
   //   所以 2026-10-18 又收回 4 bit：腾码的方式是把两个"没人用/极少用"的
   //   操作去掉 ——
   //     · GROL（统一循环移位，码 8）：rol/roli 两条指令一并删除
   //       （C 后端从不生成 rotate；只有手写测试 asm 用过）
   //     · MULH（乘法高 32 位，码 13）：**从来没有指令用到它**（死码），
   //       而且它的高半部分在 2026-10-05 前是错的（见 mul32.v 的注释）
   //   空出来的 8/13 正好给 SEXT8/SEXT16；11 原本就是空码，给 SRA。
   localparam	      
		      OP_NOP  = 0,
		      OP_ADD  = 1,  // 加法: param_in_1 + param_in_2
		      OP_SUB  = 2,  // 减法: param_in_1 - param_in_2
		      OP_AND  = 3,  // 与:   param_in_1 & param_in_2
		      OP_OR   = 4,  // 或:   param_in_1 | param_in_2
		      OP_XOR  = 5,  // 异或: param_in_1 ^ param_in_2
		      OP_NOR  = 6,  // 或非: ~(param_in_1 | param_in_2)
		      //统一左移：根据移动量的符号位(第5位)决定左右移，为1右移
		      OP_GSHL = 7,
		      OP_SEXT8 = 8,  // 8→32 符号扩展（原 GROL 的码）
		      OP_CMP  = 9,  // 有符号比较： param_in_1 与 param_in_2：
		      //大于 ：result=1 小于:result=-1(0xffff) 等于:result=0
		      OP_CMPU = 10, // 无符号比较
		      OP_SRA   = 11, // 算术右移（原空码）
		      OP_MULL = 12,
		      OP_SEXT16= 13, // 16→32 符号扩展（原 MULH 的码）
		      OP_DIVU = 14,
		      OP_REMU = 15;	//位提取
      
   wire [31:0]	      p1 = param_in_1,
		      p2 = param_in_2; 

   wire		      shift_sign = p2[5];
   wire [4:0]	      shift_bits = p2[4:0];
   
   reg [31:0]	      get_result;
   
   assign RZF = result == 0;
   assign PQF = p1 == p2;
   
   assign GTF = $signed(p1) > $signed(p2);   
   assign LTF = $signed(p1) < $signed(p2);
   wire GTUF  = p1 > p2;   
   wire LTUF  = p1 < p2;
   
   assign GQF = GTF || PQF;   
   assign LQF = LTF || PQF;   // 内部信号已作为输出端口引出
   wire GQUF  = GTUF || PQF;   
   wire	LQUF  = LTUF || PQF;

   wire sel_du = operate == OP_DIVU || operate == OP_REMU;
   wire sel_mu = operate == OP_MULL;   // MULH 已删除（码 13 给 SEXT16）

`ifdef USE_MULDIV
   //(默认)不定义 USE_MULDIV 时整个乘除法被裁掉，需要时加 -D USE_MULDIV 打开
   //子模块内部信号的显式声明，替代原有的层次引用
   wire        div_done, mtpl_done;
   wire [31:0] div_quotient, div_remainder;
   wire [31:0] mtpl_product_low, mtpl_product_high;

   divider_32 div_unit(.clk(clk),
		       .rst(rst),
		       .ce(ce),
		       .divident_in(p1),
		       .divisor_in(p2),
		       .start(sel_du),
		       .quotient(div_quotient),
		       .remainder(div_remainder),
		       .done(div_done)
		       );

   multiplier_32 mtpl_unit(.clk(clk),
			   .rst(rst),
			   .ce(ce),
			   .multiplicand_in(p1),
			   .multiplier_in(p2),
			   .start(sel_mu),
			   .product_low(mtpl_product_low),
			   .product_high(mtpl_product_high),
			   .done(mtpl_done)
			   );
`else
   //条件禁用乘除法：用常量顶替，结果恒 0、done 恒 1（不会把微码卡住）
   wire        div_done  = 1'b1,
	       mtpl_done  = 1'b1;
   wire [31:0] div_quotient  = 32'b0,
	       div_remainder = 32'b0;
   wire [31:0] mtpl_product_low  = 32'b0,
	       mtpl_product_high = 32'b0;
`endif
   
   assign done = sel_du ? div_done : 
		 sel_mu ? mtpl_done :
		 1; //不应该因为组合逻辑操作卡住
   
   always@(*) 
      case (operate)
	OP_NOP:             get_result = p1; //直通
	OP_ADD:             get_result = p1 + p2;
        OP_SUB:             get_result = p1 - p2;
        OP_AND:             get_result = p1 & p2;
        OP_OR:              get_result = p1 | p2;
        OP_XOR:             get_result = p1 ^ p2;
        OP_NOR:             get_result = ~(p1 | p2);
	
	//统一左移
	OP_GSHL: get_result = shift_sign ? p1 >> shift_bits :
			      p1 << shift_bits;
		
	// 算术右移：data = p1，移位量 = p2[4:0]（与 GSHL 不同，不看 p2[5] 方向位）
	OP_SRA:   get_result = $signed(p1) >>> p2[4:0];
	// 符号扩展：纯连线
	OP_SEXT8: get_result = {{24{p1[7]}},  p1[7:0]};
	OP_SEXT16:get_result = {{16{p1[15]}}, p1[15:0]};

	//有符号比较
	OP_CMP: get_result = GTF ? 1 :
			    LTF ? 32'hffff_ffff :
			    0;
	//无符号比较
	OP_CMPU: get_result = GTUF ? 1 :
			     LTUF ? 32'hffff_ffff :
			     0;

	//乘法（只取低 32 位；高 32 位原来给 MULH，2026-10-18 删除该码，
	//mtpl_product_high 现在无人使用 —— 端口保留给 mul32 自己的单元测试）
	OP_MULL: get_result = mtpl_product_low;
	
	//除法
	OP_DIVU: get_result = div_quotient;
	OP_REMU: get_result = div_remainder;
				
	default:             get_result = 32'b0;  // 默认输出0
      endcase // case (operate)
   
   assign result = get_result;
   
endmodule
