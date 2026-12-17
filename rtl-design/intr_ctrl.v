module intr_ctrl#(
    parameter 
        N_IRQ = 16,              // 支持的中断源数量（16 = 半个 32 位字；32 会把向量表读 mux
                                 // 涨到 96% LUT4，见 irq_map.v 文件头）
        data_digits = 32,        // 总线数据宽度
        addr_bits = 8            // 寄存器地址宽度
)(
    input wire			 clk, rst,

    // handshake bus（内存总线接口）
    input wire			 req_valid, // 请求有效
    output wire			 req_ready, // 准备好接收请求
    output wire			 req_done,  // 传输完成脉冲
    
    input wire			 req_write, // 写使能，低电平读取
    input wire [data_digits-1:0] req_addr,  // 寄存器地址
    input wire [data_digits-1:0] req_wdata, // 写数据
    output reg [data_digits-1:0] req_rdata, // 读数据
    output reg [1:0]		 status,    // 状态机状态

    // 统一中断请求输入（不关心外设类型）
    input wire [N_IRQ-1:0]	 irq_lines, // 来自各外设的中断请求
    
    // 中断输出到 CPU
    output wire			 intr,	    // 中断信号
    // 当前中断源 ID（4 位 = 16 源）。无挂起时 = 4'hF（15）：irq_map 把 bit15
    // 保留不分配，所以 15 不会与任何真实源冲突（= IRQ_NONE）。
    output reg [3:0]		 intr_id,
    output wire [31:0]		 isr_entry, // ISR 入口地址

    // 中断返回地址（寄存器本体在本模块，见文件头「iret_addr 的归属」）
    input wire [data_digits-1:0] cpu_pc,       // CPU 取指地址（**组合直通**）
    input wire			 iret_capture, // 中断被接受那一拍的单周期脉冲（组合）
    output reg [data_digits-1:0] iret_addr,    // 返回地址寄存器；MMIO 0x3E0 读写

    // 中断使能"随 iret 恢复"（见文件头「中断使能的归属」）
    input wire			 iret_restore  // iret 执行那一拍的单周期脉冲（**组合**）
);
      
   reg [31:0] isr_addr [N_IRQ-1:0]; //isr 入口地址
   reg [N_IRQ-1:0] isr_en, isr_trig_type, //isr 使能，isr 触发类型：高电平 (0) 还是上跳沿 (1)
		   irq_trig, irqs, past_irq_line_stat; //请求，上一个状态
   
   reg		   isr_global_en; //总开关（软件写 0x00 = 立刻生效；iret = 从 iret_glb_en 恢复）
   reg		   iret_glb_en;   //0x3E4：**下一次 iret 之后**的中断使能（复位 **1**，见文件头）
   
   assign intr = irqs != 0; //中断请求
   wire   any_irq = |irqs;  //有挂起（优先级编码/向量选择共用；见下面的编码器注释）

   wire [31:0] isr_entry_comb = any_irq ? isr_addr[intr_id] : 32'h0;
   reg  [31:0] isr_entry_r;
   always @(posedge clk)
     if (rst) isr_entry_r <= 32'h0;
     else     isr_entry_r <= isr_entry_comb;
   assign isr_entry = isr_entry_r;

   integer i;

   wire [3:0] prio_id;
   assign prio_id[3] = ~(|irqs[7:0]);
   wire [7:0] p8 = prio_id[3] ? irqs[15:8] : irqs[7:0];
   assign prio_id[2] = ~(|p8[3:0]);
   wire [3:0] p4 = prio_id[2] ? p8[7:4] : p8[3:0];
   assign prio_id[1] = ~(|p4[1:0]);
   wire [1:0] p2 = prio_id[1] ? p4[3:2] : p4[1:0];
   assign prio_id[0] = ~p2[0];
   always @(*) intr_id = prio_id;
   
   localparam st_ready = 0, st_done = 1;

   assign req_ready = status == st_ready;
   assign req_done = status == st_done;

   localparam isr_addr_start =  32'h00000020;
   // 附属寄存器区贴窗口顶部（见文件头的「地址分区」）
   localparam [15:0] iret_addr_off = 16'h03E0;

   wire	      is_access_isr_vec_table = 
	      (req_addr >= isr_addr_start) &&
	      req_addr < (isr_addr_start + N_IRQ * 4) &&
	      req_addr[1:0] == 2'b00;
   wire [3:0] isr_index = (req_addr - isr_addr_start) >> 2;  // 4 位：N_IRQ=16
   
   // 零扩展：N_IRQ 位的使能/触发类型 → 32 位总线数据。
   //   ⚠ 不用 `{{(32-N_IRQ){1'b0}}, val}`：N_IRQ=32 时复制次数为 0，部分工具
   //     直接报错。函数赋值左边就是 32 位，窄值会自动零扩展。
   function [31:0] zext32;
      input [31:0] v;
      begin zext32 = v; end
   endfunction

   //状态更新逻辑 posedge clk（复位也在这里做 —— status 只能有一个驱动者，
   //单沿化后如果还让数据块写 status 就会变成同拍竞争）
   always@(posedge clk)
     if(rst) status <= st_ready;
     else case(status)
       st_ready: if(req_valid)  status <= st_done;
       st_done:  if(!req_valid) status <= st_ready;
       default:  status <= st_ready;
     endcase
   
   //数据更新逻辑 posedge clk（原为 negedge，见文件头时序约定）
   integer j, k, l;
   always@(posedge clk)
     begin
	past_irq_line_stat <= irq_lines;//锁存当前状态
	if(rst)begin //复位逻辑
	   req_rdata <=0;
	   for(j = 0; j < N_IRQ; j = j + 1)
	     isr_addr[j] <= 0;
	   isr_en <= 0;
	   isr_trig_type <= 0;
	   irqs <= 0; irq_trig <= 0;
	   isr_global_en <= 0;
	   iret_glb_en <= 1;
	   past_irq_line_stat <= 0;
	   iret_addr <= 0;
	end // if (rst)
	else begin
	   // 中断返回地址：硬件捕获优先，其次软件写（见文件头「优先级」）
	   if(iret_capture)
	     iret_addr <= cpu_pc;
	   else if(status == st_ready && req_valid && req_write &&
		   req_addr == iret_addr_off)
	     iret_addr <= req_wdata;

	   irqs <= irqs | irq_trig; //采集触发脉冲（复位拍不能走这句）
	   // 检测中断发生，变成触发脉冲
	   for(k = 0; k < N_IRQ; k = k + 1)begin
	      irq_trig[k] <= 0; //默认非触发状态
	      if(isr_global_en && isr_en[k] && irq_lines[k])
		if(~isr_trig_type[k])irq_trig[k] <= 1;//电平触发
		else if(~past_irq_line_stat[k])irq_trig[k] <= 1;//上升沿触发
	   end
	   
	   case(status)
	     st_ready:begin
		if(req_valid)begin
		   if(req_write) //写入逻辑
		     case(req_addr)
		       8'h00: isr_global_en <= req_wdata == 1; //全局中断使能		  
		       8'h04: isr_en <= req_wdata[N_IRQ-1:0]; //具体中断使能
		       8'h08: isr_trig_type <= req_wdata[N_IRQ-1:0]; //中断触发方式
		       8'h0c:  //软件手动清除中断标志位
			 irqs <= ~req_wdata & irqs; //写入 1 清除对应位
		       8'h10: //软件手动触发中断，复用中断号寄存器的地址		
			 irqs <= req_wdata | irqs; //写入 1 触发对应位
		       16'h03E4: iret_glb_en <= req_wdata != 0; //下一次 iret 后的中断使能
		       default: //ISR 入口配置
			 if(is_access_isr_vec_table) 
			   isr_addr[isr_index] <= req_wdata;
		     endcase
		   else //读取逻辑
		     case(req_addr)
		       8'h00: req_rdata <= zext32(isr_global_en);
		       8'h04: req_rdata <= zext32(isr_en);
		       8'h08: req_rdata <= zext32(isr_trig_type);
		       8'h0c: req_rdata <= zext32(irqs);
		       // 当前中断号，只读；**无挂起时 = 31**（bit31 在 irq_map 里保留）
		       8'h10: req_rdata <= zext32(intr_id);
		       // ⚠ 用**组合值**而不是已寄存的 isr_entry：req_rdata 本身已经是
		       //    寄存器，若再串一级，软件读 0x14 会比改动前晚一拍。
		       //    保持软件可见时序一字不变。
		       8'h14: req_rdata <= isr_entry_comb; //当前中断入口，只读
		       // 避免在ISR中花费时间通过中断号查找
		       
		       16'h03E0: req_rdata <= iret_addr; //中断返回地址，可读可写
		       16'h03E4: req_rdata <= zext32(iret_glb_en); //下一次 iret 后的中断使能
		       default:
			 if(is_access_isr_vec_table)
			   req_rdata <= isr_addr[isr_index];
			 else req_rdata <= 0;
		     endcase // case (req_addr)
		end // if (req_valid)
	     end // case: st_ready
	   endcase // case (status)

	   if(iret_restore)
	     isr_global_en <= iret_glb_en;
	end // else: !if(rst)
     end

endmodule
