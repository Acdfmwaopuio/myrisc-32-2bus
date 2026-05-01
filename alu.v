module alu 
  (
    input [3:0]	  operate,    // 操作码
    input [31:0]  param_in_1, // 第一个操作数
    input [31:0]  param_in_2, // 第二个操作数
    output [31:0] result, // 输出结果
    output RZF,	//result 0 flag
    output PQF,	//parameters equal flag
    output GTF,	//p1 > p2
    output LTF,	//p1 < p2
    output GQF,	//p1 >= p2
    output LQF //p1 <= p2
   );
   assign RZF = result == 0;
   assign PQF = param_in_1 == param_in_2;
   assign GTF = param_in_1 > param_in_2;   
   assign LTF = param_in_1 < param_in_2;
   assign GQF = GTF || PQF;   
   assign LQF = LTF || PQF;
   
   
   // 操作码定义
   localparam	      
		      OP_NOP  = 0,
		      OP_ADD  = 1,  // 加法: param_in_1 + param_in_2
		      OP_SUB  = 2,  // 减法: param_in_1 - param_in_2
		      OP_AND  = 3,  // 与:   param_in_1 & param_in_2
		      OP_OR   = 4,  // 或:   param_in_1 | param_in_2
		      OP_XOR  = 5,  // 异或: param_in_1 ^ param_in_2
		      OP_NOT  = 6,  // 非:   ~param_in_1 (忽略 param_in_2)
		      OP_ROL  = 7,  // 左循环: 循环左移 param_in_1 by param_in_2[3:0]
		      OP_ROR  = 8,  // 右循环: 循环右移 param_in_1 by param_in_2[3:0]
		      OP_CMP  = 9,  // 比较： param_in_1 与 param_in_2：
		      //大于 ：result=1 小于:result=-1(0xffff) 等于:result=0
		      OP_SHL  = 10,
		      OP_SHR  = 11; 
   
   wire [31:0]	      p1 = param_in_1,
		      p2 = param_in_2; 

   wire [4:0]	      shift_bits = p2[4:0];
   
   reg [31:0]	      get_result;
   
   always@(*)begin     
      case (operate)
        OP_ADD:             get_result = p1 + p2;
        OP_SUB:             get_result = p1 - p2;
        OP_AND:             get_result = p1 & p2;
        OP_OR:              get_result = p1 | p2;
        OP_XOR:             get_result = p1 ^ p2;
        OP_NOT:             get_result = ~p1;  // 忽略 p2
	
        OP_ROL:           //实现 32 位循环左移          
          get_result = (p1 << shift_bits) | (p1 >> (32 - shift_bits));
	OP_ROR:             // 实现 32 位循环右移
          get_result = (p1 >> shift_bits) | (p1 << (32 - shift_bits));
	
	OP_SHL: get_result = (p1 << shift_bits);
	OP_SHR: get_result = (p1 >> shift_bits);
	
	//无符号比较
	OP_CMP:get_result=(p1 > p2)?1:
			  (p1 < p2)?32'hffff_ffff:
			  0;
	default:             get_result = 32'b0;  // 默认输出0
      endcase // case (operate)
   end
   
   assign result = get_result;
   
endmodule
