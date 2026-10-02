//=============================================================================
// intr_ctrl.v -- 中断控制器（触发脉冲 + 挂起标志），挂 0xFFFF_F000
//
// 时序约定（单沿化，2026-10-02）
// ---------------------------------------------------------------------------
//   本模块原来把"数据更新逻辑"放在 `always@(negedge clk)`，这是为了做
//   **同拍返回读数据**（主机在拉高 req_valid 的那个 posedge 之后半个周期就能
//   读到 req_rdata）。代价是模块里同时有 negedge 与 posedge 触发器，而它的
//   输出（irqs/intr_id/isr_entry）要进 CPU 核 —— 综合后出现
//   `soc.ic.irqs_DFFNRE_Q*.Q (negedge) → soc.cu.rf.regs (posedge)` 这种
//   cross-edge 路径，fmax 只能按**半个周期**算。
//
//   现在整个数据块都挪到 posedge：读出数据比原来晚半个周期，但按
//   agent/握手总线协议.md §读操作 的契约（"req_done=1 期间 req_rdata 稳定"）
//   并不违约 —— 因为 status 也是在同一个 posedge 从 st_ready 跳到 st_done，
//   数据与 req_done 是**同拍**成立的，主机在 done 那一拍锁存即可。
//   本文件不再有任何 negedge 触发器。
//
//   另外把 status 的复位收进状态机本身：单沿化之前两个 always 块分别在不同
//   边沿写 status（复位在 negedge 块），挪到同一沿后就成了同拍竞争，所以这里
//   只留**一个**驱动者。
//=============================================================================
module intr_ctrl#(
    parameter 
        N_IRQ = 8,               // 支持的中断源数量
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
    output reg [3:0]		 intr_id,   // 当前中断源 ID
    output wire [31:0]		 isr_entry  // ISR 入口地址
);
      
   reg [31:0] isr_addr [N_IRQ-1:0]; //isr 入口地址
   reg [N_IRQ-1:0] isr_en, isr_trig_type, //isr 使能，isr 触发类型：高电平 (0) 还是上跳沿 (1)
		   irq_trig, irqs, past_irq_line_stat; //请求，上一个状态
   
   reg		   isr_global_en; //总开关
   
   assign intr = irqs != 0; //中断请求
   assign isr_entry = intr_id[3] == 0 ? isr_addr[intr_id] : 0;

   integer i;
`define assign_irqid(n) if(irqs[n])intr_id = n
   always@(*)begin //irq 优先级编码，得到中断号      
      `assign_irqid(0);
else `assign_irqid(1);
else `assign_irqid(2);
else `assign_irqid(3);
else `assign_irqid(4);
else `assign_irqid(5);
else `assign_irqid(6);
else `assign_irqid(7);
      else intr_id = 4'hF;//无效
   end // always@ (*)
   
   localparam st_ready = 0, st_done = 1;

   assign req_ready = status == st_ready;
   assign req_done = status == st_done;

   localparam isr_addr_start =  32'h00000020;

   wire	      is_access_isr_vec_table = 
	      (req_addr >= isr_addr_start) &&
	      req_addr < (isr_addr_start + N_IRQ * 4) &&
	      req_addr[1:0] == 2'b00;
   wire [2:0] isr_index = (req_addr - isr_addr_start) >> 2;  
   
   // 宏定义 - 简化零扩展语法
`define ZEXT(val)  {{(32-N_IRQ){1'b0}}, (val)}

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
	   past_irq_line_stat <= 0;
	end // if (rst)
	else begin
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
		       default: //ISR 入口配置
			 if(is_access_isr_vec_table) 
			   isr_addr[isr_index] <= req_wdata;
		     endcase
		   else //读取逻辑
		     case(req_addr)
		       8'h00: req_rdata <= `ZEXT(isr_global_en);
		       8'h04: req_rdata <= `ZEXT(isr_en);
		       8'h08: req_rdata <= `ZEXT(isr_trig_type);
		       8'h0c: req_rdata <= `ZEXT(irqs);
		       8'h10: req_rdata <= {{(32-3){1'b0}}, (intr_id)}; //当前中断号，只读
		       8'h14: req_rdata <= isr_entry; //当前中断入口，只读
		       // 避免在ISR中花费时间通过中断号查找
		       
		       default:
			 if(is_access_isr_vec_table)
			   req_rdata <= isr_addr[isr_index];
			 else req_rdata <= 0;
		     endcase // case (req_addr)
		end // if (req_valid)
	     end // case: st_ready
	   endcase // case (status)
	end // else: !if(rst)
     end

endmodule
