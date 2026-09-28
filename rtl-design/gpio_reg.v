module gpio_reg #
  (
    parameter data_digits = 32
   )
   (
     input			     clk, rst,

     input wire			     req_valid,
     input wire			     req_we, // 写使能，低电平为读取
     input wire [data_digits - 1:0]  req_wdata,

     output wire [data_digits - 1:0] req_rdata,
     output wire		     req_ready,
     output wire		     req_done,

     inout wire			     gpio    // 引脚
   );

   //声明时给初值：复位还没来之前仿真里也是确定值（与提取前一致）
   reg odr = 1'b0,
       idr = 1'b0;
   always@(posedge clk) idr <= rst ? 0 : gpio;
   
   always@(posedge clk)
     if(rst) odr = 1'b0;
     //只在写事务里更新。本寄存器是幂等的（同一个值写几遍都一样），所以没加
     //"仅事务第一拍"的保护；换成"写 1 清中断 / 读清标志"那类寄存器时必须加
     //一拍 in_txn 保护，否则主机多持一拍 valid 就会触发两次。
     else if(req_valid && req_we) odr = req_wdata[0];

   assign gpio      = odr;
   //只回读 bit0，高 31 位恒 0（与提取前一致）
   assign req_rdata = {{(data_digits - 1){1'b0}}, idr};

   assign req_ready = 1'b1;		//单周期设备：随时可接单
   assign req_done  = 1'b1;		//←─ 要与事务绑定就改成 req_valid
   
endmodule
