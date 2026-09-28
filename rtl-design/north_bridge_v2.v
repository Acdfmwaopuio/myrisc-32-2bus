// 北桥：只做「地址译码 + 片选 + 回读 mux」。设备一律由 soc.v 例化。
//
// 为什么设备要搬出去：
//   1. 桥的职责应该只有互连。原来它同时兼着 usart/内存/中断控制器的例化，
//      连 USE_USART 的条件编译都在这里，设备一增减桥就得跟着改。
//   2. 下一步要把桥做成 M 主 N 从，从机端口必须是"从模块外部引出的端口"
//      才能参数化。本次先只改形态、不改行为：译码表、片选、回读 mux 一字不差。
//
// 从机侧信号分两类：
//   - 公共通路 s_addr/s_wdata/s_byte_en/s_we：与主机侧直连。这与原来"四个设备
//     都接同一份 req_addr/req_wdata/req_we"完全等价。
//   - 每个从机一根门控 valid（= req_valid && 该设备片选）：one-hot，同一拍最多
//     一根为 1。原来这个与是写在例化处的 `req_valid && mem_sel`。
//   - 片选（mem_sel/ic_sel/uc1_sel/gpio_sel）只在本模块内部生成，并与 req_valid
//     相与得到上面那些 valid。片选不引出端口：地址译码是桥的内部实现，外面
//     （包括 tb）不该依赖它；设备侧只看到"这一拍这笔事务是不是我的"。
module north_bridge_v2 #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk, rst,	// 本次未用（纯组合），留给下一步的仲裁器

    //对外接口 cpu为主机 本模块为从机
     output reg			     req_done,	     // 请求传输完成脉冲
     output reg			     req_ready,	     // 总线设备就绪
     output reg [data_digits - 1:0]  req_rdata,	     // 读数据
     input wire			     req_we,	     // 写使能，低电平为读取
     input [data_digits - 1:0]	     req_addr,	     // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	     // 写数据
     input wire			     req_valid,	     // 请求有效
     input wire [data_bytes - 1:0]   req_byte_en,    // 字节使能

    //对外接口 从机侧公共通路（广播给所有从机，桥不加工）
     output wire [data_digits - 1:0] s_addr,	     // 请求地址
     output wire [data_digits - 1:0] s_wdata,	     // 写数据
     output wire [data_bytes - 1:0]  s_byte_en,	     // 字节使能
     output wire		     s_we,	     // 写使能

    //从机 0：内存 0x0000_0000 - 0x0000_FFFF
     output wire		     mem_valid,	     // = req_valid && mem_sel
     input wire			     mem_ready,	     // 从机就绪
     input wire			     mem_done,	     // 传输完成
     input wire [data_digits - 1:0]  mem_rdata,	     // 读数据

    //从机 1：中断控制器 0x0001_0000 - 0x0001_03FF
     output wire		     ic_valid,
     input wire			     ic_ready,
     input wire			     ic_done,
     input wire [data_digits - 1:0]  ic_rdata,

    //从机 2：片上 usart1 0x0001_0400 - 0x0001_07FF
     output wire		     uc1_valid,
     input wire			     uc1_ready,
     input wire			     uc1_done,
     input wire [data_digits - 1:0]  uc1_rdata,

    //从机 3：简单 GPIO 0x0001_0800 - 0x0001_0BFF
     output wire		     gpio_valid,
     input wire			     gpio_ready,
     input wire			     gpio_done,
     input wire [data_digits - 1:0]  gpio_rdata
   );

   //内存选中：地址：低64KB 0x0000_xxxx
   wire			    mem_sel = req_addr[31:16] == 16'b0;

   //选中64K to 128K-1 共64K 地址
   wire			    sel_64K_add_64K = req_addr[31:16] == 16'h1;

   //中断控制器选中：地址：64K to 65K-1
   wire			    ic_sel = sel_64K_add_64K && 
                            req_addr[15:10] == 6'b0; //0 to 1K-1

   //usart1选中：65K to 66K-1
   wire			    uc1_sel = sel_64K_add_64K && 
			    req_addr[15:10] == 6'b1; //1K to 2K-1;

   //简单 GPIO 选中：0x0001_0800 - 0x0001_0BFF (addr[15:10] == 2)
   wire			    gpio_sel = sel_64K_add_64K && 
			    req_addr[15:10] == 6'b10;

   //公共通路直连：桥在数据通路上不做任何加工
   assign s_addr    = req_addr;
   assign s_wdata   = req_wdata;
   assign s_byte_en = req_byte_en;
   assign s_we      = req_we;

   //片选 + valid：取代原来写在例化处的 `req_valid && *_sel`
   assign mem_valid  = req_valid && mem_sel;
   assign ic_valid   = req_valid && ic_sel;
   assign uc1_valid  = req_valid && uc1_sel;
   assign gpio_valid = req_valid && gpio_sel;

   //片选信号分配：三个 sel 互斥，使用并行 mux($pmux) 而非优先级链
   task nb_sel_assign;
      input [data_digits - 1:0] rd;
      input			dn, ry;
      begin
	 req_rdata = rd;
	 req_done  = dn;
	 req_ready = ry;
      end
   endtask

   wire [3:0] __sel = {gpio_sel, ic_sel, mem_sel, uc1_sel};
   
   always@(*)     
     case (__sel)
       4'b1000: nb_sel_assign(gpio_rdata, gpio_done, gpio_ready); //简单 GPIO
       4'b0100: nb_sel_assign(ic_rdata,   ic_done,   ic_ready);	  //中断控制器
       4'b0010: nb_sel_assign(mem_rdata,  mem_done,  mem_ready);  //内存
       4'b0001: nb_sel_assign(uc1_rdata,  uc1_done,  uc1_ready);  //片上usart1
       //未译码地址：不选任何设备，ready/done 都给 1防止卡死。
       default: nb_sel_assign(0,1,1);
     endcase
     
endmodule
