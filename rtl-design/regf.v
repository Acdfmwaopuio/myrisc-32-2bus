module regf#
  (
   parameter data_msb = 32,
   parameter regA_msb = 16,
   // 上下文（= 寄存器组）个数。物理上是"一根地址线复制出来的维度"，
   //   见下面「上下文维度」那一节。32 组 × 16 个 = 512 行，正好是一块
   //   SDPX9B 在 32/36 位宽下能装下的全部（9 根地址线）。
   parameter ctx_msb  = 32,
   
   parameter data_msb_pos = data_msb - 1,
   parameter regA_msb_pos = regA_msb - 1,
   parameter regA_bitwide = $clog2(regA_msb),
   parameter regA_bitwide_msb_pos = regA_bitwide - 1,
   parameter ctx_bitwide = $clog2(ctx_msb),
   parameter ctx_bitwide_msb_pos = ctx_bitwide - 1,
   // BSRAM 地址 = {组号, 寄存器号}。0 号条目（每个组）恒 0，判 0 只看低半段。
   parameter addr_bitwide = regA_bitwide + ctx_bitwide
   )
   //IO端口定义
   (
     input			    clk,
     input			    rst,
     // 时钟使能（P3）。写口是被 ce 门住的。
     input			    ce,

     // 当前上下文（寄存器组）号。**本版恒为 0** —— 还没有任何指令/调试口
     //   能写它，见文件头「上下文维度」。
     input [ctx_bitwide_msb_pos:0]  ctx,
     
     input [regA_bitwide_msb_pos:0] wa,	     // 写地址（组内寄存器号）
     input [data_msb_pos:0]	    wd,	     // 写入数据
     input			    we,	     // 写使能
   
     input [regA_bitwide_msb_pos:0] ra1,     // 读地址1（组内寄存器号）
     input [regA_bitwide_msb_pos:0] ra2,     // 读地址2（组内寄存器号）

     output [data_msb_pos:0]	    rd1,
     output [data_msb_pos:0]	    rd2,
    //debug
     input [regA_bitwide_msb_pos:0] regA,
     // DM 正在读寄存器堆：把端口 A 的地址让给 {dbg_ctx, regA}
     input			    dbg_sel,
     input [ctx_bitwide_msb_pos:0]  dbg_ctx,
     output [data_msb_pos:0]	    regV
   );

   parameter	 r0_addr = 0;
   parameter	 r0_value = 0;


   // 有效写脉冲。**只看组内寄存器号**：0 号条目靠这个在每个组里都恒为 0。
   wire we_int = ce & we & (wa != 0);

   wire [addr_bitwide-1:0] waddr = {ctx, wa};

   wire [regA_bitwide_msb_pos:0] ra1_eff = dbg_sel ? regA : ra1;
   wire [addr_bitwide-1:0]       raddr1  = {dbg_sel ? dbg_ctx : ctx, ra1_eff};

   wire [addr_bitwide-1:0]       raddr2  = {ctx, ra2};

   rf_ram_2r1w #(
	       .DW (data_msb),
	       .AW (addr_bitwide)
	       ) u_ram (
			.clk    (clk),
			.we     (we_int),
			.waddr  (waddr),
			.wdata  (wd),
			.raddr1 (raddr1),
			.raddr2 (raddr2),
			.rdata1 (rd1),
			.rdata2 (rd2)
			);

   // 调试口复用读口 1（DM 读寄存器堆时 rd1 没人用）。
   assign regV = rd1;

`ifdef test
   task reset_regs;
      integer i;  
      for (i = 0; i < (1 << addr_bitwide); i = i + 1)
	u_ram.mem[i] = 0;
   endtask // reset_regs      
   always @ (negedge clk) if(rst) reset_regs();     
`endif

endmodule
