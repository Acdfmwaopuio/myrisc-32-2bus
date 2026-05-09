module alu 
  (
    input [3:0]	  operate,    // 操作码
    input [31:0]  param_in_1, // 第一个操作数
    input [31:0]  param_in_2, // 第二个操作数
    output [31:0] result,     // 输出结果
    output	  RZF,	      //result 0 flag
    output	  PQF,	      //parameters equal flag
    output	  GTF,	      //p1 > p2
    output	  LTF,	      //p1 < p2
    output	  GQF,	      //p1 >= p2
    output	  LQF,	      //p1 <= p2
    output	  done //for div/mul/rem operate	  
   );   
   
   // 操作码定义
   localparam	      
		      OP_NOP  = 0,
		      OP_ADD  = 1,  // 加法: param_in_1 + param_in_2
		      OP_SUB  = 2,  // 减法: param_in_1 - param_in_2
		      OP_AND  = 3,  // 与:   param_in_1 & param_in_2
		      OP_OR   = 4,  // 或:   param_in_1 | param_in_2
		      OP_XOR  = 5,  // 异或: param_in_1 ^ param_in_2
		      OP_NOT  = 6,  // 非:   ~param_in_1 (忽略 param_in_2)
		      //统一左移：根据移动量的符号位(第5位)决定左右移，为1右移
		      OP_GSHL = 7,
		      //统一循环左移：根据移动量的符号位(第5位)决定循环左右移，为1循环右移
		      OP_GROL = 8,		      
		      OP_CMP  = 9,  // 有符号比较： param_in_1 与 param_in_2：
		      //大于 ：result=1 小于:result=-1(0xffff) 等于:result=0
		      OP_CMPU = 10, // 无符号比较
		      OP_GSHLA = 11, //统一算术左移
		      OP_BIT_EXTR = 12,
		      OP_MUL = 13,
		      OP_DIV = 14,
		      OP_REM = 15; //位提取

   wire		      req_mul = operate == OP_MUL;
   wire		      req_div = operate == OP_DIV || operate == OP_REM;
      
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
   assign LQF = LTF || PQF;
   wire GQUF  = GTUF || PQF;   
   wire	LQUF  = LTUF || PQF;

   wire sel_du = operate == OP_DIV || operate == OP_REM;
   
   divider_32 div_unit(.clk(clk),
		       .rst(rst),
		       .divident_in(p1),
		       .divisor_in(p2),
		       .start(sel_du)
		       );
   assign done = sel_du ? div_unit.done : 0;
   
   always@(*) 
      case (operate)
        OP_ADD:             get_result = p1 + p2;
        OP_SUB:             get_result = p1 - p2;
        OP_AND:             get_result = p1 & p2;
        OP_OR:              get_result = p1 | p2;
        OP_XOR:             get_result = p1 ^ p2;
        OP_NOT:             get_result = ~p1;  // 忽略 p2
	
	//统一左移
	OP_GSHL: get_result = shift_sign ? p1 >> shift_bits :
			      p1 << shift_bits;
	//统一循环左移
	OP_GROL: get_result = shift_sign ?
			      (p1 >> shift_bits) | (p1 << (32 - shift_bits)) :
			      (p1 << shift_bits) | (p1 >> (32 - shift_bits)) ;
		
	//有符号比较
	OP_CMP: get_result = GTF ? 1 :
			    LTF ? 32'hffff_ffff :
			    0;
	//无符号比较
	OP_CMPU: get_result = GTUF ? 1 :
			     LTUF ? 32'hffff_ffff :
			     0;

	//统一算术左移
	OP_GSHLA: get_result = shift_sign ? $signed(p1) >>> shift_bits :
			       p1[31] << 31 | p1[30:0] << shift_bits;

	//位提取
	OP_BIT_EXTR: get_result = p1[shift_bits] ? 32'h1 : 0;

	//乘法
	//OP_MUL: get_result = div_unit.quotient;
	
	//除法
	OP_DIV: get_result = div_unit.quotient;
	OP_REM: get_result = div_unit.remainder;
				
	default:             get_result = 32'b0;  // 默认输出0
      endcase // case (operate)
   
   assign result = get_result;
   
endmodule
