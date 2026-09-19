module regf#
  (
   parameter data_msb = 32,
   parameter regA_msb = 16,
   
   parameter data_msb_pos = data_msb - 1,
   parameter regA_msb_pos = regA_msb - 1,
   parameter regA_bitwide = $clog2(regA_msb),
   parameter regA_bitwide_msb_pos = regA_bitwide - 1    
   )
   //IO端口定义
   (
     input			    clk,
     input			    rst,
     
     input [regA_bitwide_msb_pos:0] wa,	     // 读地址0
     input [data_msb_pos:0]	    wd,	     // 写入数据
     input			    we,	     // 写使能
  
     input [regA_bitwide_msb_pos:0] ra1,     // 读地址1
     input [regA_bitwide_msb_pos:0] ra2,     // 读地址2

     output [data_msb_pos:0]	    rd1,
     output [data_msb_pos:0]	    rd2,
    //debug
     input [regA_bitwide_msb_pos:0] regA,
     output [data_msb_pos:0]	    regV
   );

   parameter	 r0_addr = 0;
   parameter	 r0_value = 0;
   
   reg [data_msb_pos:0]	 regs [1:regA_msb_pos];  // 寄存器1到15，r0为硬连线0

   // 写操作（数据下降沿同步写入）
   always @(posedge clk) 
     if (we && wa != 0)regs[wa] = wd;
        // 注意：写入 rwa0 == 0 时，忽略写操作
`ifdef test
   //通过rst同步清空寄存器
   task reset_regs;
      integer i;  
      for (i = 1; i <= regA_msb_pos; i = i + 1)
	regs[i] = 0;
   endtask // reset_regs      
   always @ (posedge clk) if(rst) reset_regs();     
`endif
   // 读操作（组合逻辑输出） 使用宏
`define RD_ASSIGN(rd, ra) assign rd = (ra == 0) ? 0 : regs[ra];
   
   `RD_ASSIGN(rd1, ra1)
   `RD_ASSIGN(rd2, ra2)
   //debug
   `RD_ASSIGN(regV,regA)   
   
endmodule
   
