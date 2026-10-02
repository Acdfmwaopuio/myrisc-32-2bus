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
     // 时钟使能（P3）。写口是被 ce 门住的；读口是组合的，不受影响。
     // 停机期间"写一个寄存器"就是靠 ce 单独放一拍 —— 见 cpu_2bus_ver.v。
     input			    ce,
     
     input [regA_bitwide_msb_pos:0] wa,	     // 写地址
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

   // 写操作。
   // ⚠ 时钟沿（**实验改动，见 git diff**）：
   //   本来这里写的是 `always @(negedge clk)` —— 理由是：本模块的 clk 端口以前
   //   接的是 cpu 的**取反时钟**（`.clk(~clk)`），所以 `posedge` 就是真实时钟的
   //   **下降沿**；P3 换成时钟使能之后端口直接吃自由时钟，于是把 `posedge` 改成
   //   `negedge` 来保持"沿完全一样、行为逐拍不变"（P3.0 的 IPC 表逐位对得上就
   //   靠这个）。
   //   但**负沿写**会让 yosys 把 regs 推成 BSRAM 之后必须在时钟路上插一个 LUT
   //   反相器（Gowin 的 BSRAM 只有正沿时钟脚）—— 那支时钟因此上不了专用时钟
   //   树，nextpnr 报 `Failed to route net 'cpu_clk' ... using dedicated routing`，
   //   并且多出一个 3ns 偏斜的"第二时钟域"。这次实验就是把写口改回**正沿**，
   //   看 CPU 在仿真里还对不对（若能过，就能把 LUT 从时钟路上拿掉）。
   always @(posedge clk) 
     if (ce && we && wa != 0)regs[wa] <= wd;
        // 注意：写入 rwa0 == 0 时，忽略写操作
`ifdef test
   //通过rst同步清空寄存器
   task reset_regs;
      integer i;  
      for (i = 1; i <= regA_msb_pos; i = i + 1)
	regs[i] = 0;
   endtask // reset_regs      
   always @ (negedge clk) if(rst) reset_regs();     
`endif
   // 读操作（组合逻辑输出） 使用宏
   //   ⚠ 三个读口各自都需要 RAM 的一份复制（实测：每个读口 8 个 RAM16SDP4）。
   //     专用调试口 regA/regV 比"把 ra1 用 mux 切给调试器"便宜得多，
   //     理由是后者会让读通路退化成 16:1 的 mux 树。见 doc §3.4。
`define RD_ASSIGN(rd, ra) assign rd = (ra == 0) ? 0 : regs[ra];
   
   `RD_ASSIGN(rd1, ra1)
   `RD_ASSIGN(rd2, ra2)
   //debug
   `RD_ASSIGN(regV,regA)   
   
endmodule
