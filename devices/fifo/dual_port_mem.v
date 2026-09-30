module dualport_mem#
  (
    parameter data_width = 8,
   addr_width = 11,
   capacity = 1 << addr_width
   )
   (  
      input			  clk, rst,
				  we, 
      input [addr_width-1:0]	  addr1, addr2,
      input [data_width-1:0]	  din, 
      output reg [data_width-1:0] dout
      );
   reg [data_width-1:0] mem [capacity-1:0];
   
   // ⚠ 时钟块里一律用**非阻塞** `<=`。
   //
   //   原来写的是阻塞 `=`，而 addr1/addr2 是由 fifo_ctrl 里同样用阻塞 `++` 更新的
   //   queue_tail / queue_head 组合驱动出来的。同一个 posedge 上，两个 always 块
   //   的执行顺序在 Verilog 里是**未定义**的：
   //     * 若先跑 fifo_ctrl，则 queue_tail 已经 +1，本模块按**新**队尾写，
   //       而读出仍按 mem[queue_head] —— 数据整体错位一格；
   //     * 实测 iverilog 就是这个顺序：单字节环回时 mem[0] 全是 0，字节被写进了 mem[1]。
   //   硬件上"地址是被时钟边沿采到的旧值"，所以这纯粹是仿真/综合语义不一致的
   //   建模错误 —— 非阻塞赋值能让仿真与硬件一致，也去掉这个顺序依赖。
   always@(posedge clk)
     if(we) mem[addr1] <= din;

   always@(posedge clk)
     if(rst) dout <= 0;
     else dout <= mem[addr2];
                
   integer i;
   initial begin 
      dout = 0;
      for(i = 0; i < capacity; i = i + 1)
	mem[i] = 0;
   end
endmodule
