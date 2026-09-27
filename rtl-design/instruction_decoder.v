module instruction_decoder 
  (
    input [31:0]  instruct, // 32-bit instruction (little-endian byte layout)

   //format: (LSB) opcode:8, rdr/imm16(high 4bit):4, 
   // rs1:4, rs2/imm16(high 4bit):4, imm16(low 12bit):12
   
   //1: rdr被复用为imm16高4位(常用于条件跳转) 0:rs2被复用为imm16高4位(常用于load/store)
    input	  use_rdr_or_rs2,
   // Decoded fields
    output [7:0]  opcode,
    output [3:0]  rdr,	    // Write-back destination register
    output [3:0]  rs1,
    output [3:0]  rs2,
    output [31:0] simm32,   // signext 32-bit immediate
    output [31:0] uimm32    // long zero extend uimm 20bit
   );

   // Extract instruction fields
   assign opcode = instruct[7:0];
   assign rdr    = instruct[11:8];
   
   assign rs1    = instruct[15:12];
   assign rs2    = instruct[19:16];
   
   wire [11:0] bit_31_to_20    = instruct[31:20];
   //复用rdr时候rdr作为16位立即数高4位，复用rs2时从31到16位成为一个连续的16位立即数
   wire [15:0] imm16           = use_rdr_or_rs2 ? {rdr, bit_31_to_20} : {bit_31_to_20, rs2},
	       sigext          = {16{imm16[15]}};
   
   
   assign simm32 = {sigext, imm16};
   assign uimm32 = {instruct[31:12], 12'h0};
      
endmodule
