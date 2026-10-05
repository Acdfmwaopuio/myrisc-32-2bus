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
//
// 地址分区（2026-10-05 定，方案 A —— 见 test-instr/autotest/README.md）
// ---------------------------------------------------------------------------
//   本模块占 1KB 窗口（soc_v2.v 接的是 `{22'h0, ic_addr[9:0]}`，即 **0 基偏移**）：
//
//     0x000 - 0x01F   中断控制器控制/状态寄存器（8 槽）
//                     0x00 global_en / 0x04 isr_en / 0x08 trig_type
//                     0x0c irqs(W1C,R) / 0x10 sw-trigger(W),intr_id(R)
//                     0x14 isr_entry(R) / 0x18,0x1C **留空**
//     0x020 - 0x3DF   ISR 向量表 4*N_IRQ（现在 N_IRQ=8 -> 0x20..0x3F）
//     0x3E0 - 0x3FF   附属寄存器区（本模块里"不是控制器配置"的状态）
//                     0x3E0 iret_addr (R/W)  <- 第一个占用者
//
//   分区规则是"按尺寸由谁决定分段"：控制块固定小、从低地址起；向量表尺寸
//   ∝ N_IRQ、紧跟其后向上长；附属寄存器固定但会陆续增补，**贴窗口顶部**，
//   这样加中断源和加附属寄存器都不会互相侵占。
//
//   ⚠ 控制块那 8 槽是**稀缺资源**（N_IRQ>32 时 isr_en/isr_trig_type/irqs 各要
//     加一个"高位字"），所以 iret_addr 这种不属于控制器配置的东西不放那儿。
//   ⚠ N_IRQ 上限受向量表与附属区不重叠的约束：N_IRQ <= (0x3E0-0x20)/4 = 240。
//
// iret_addr 的归属（2026-10-05 从 cpu_2bus_ver.v 搬过来）
// ---------------------------------------------------------------------------
//   **寄存器本体在本模块**，是唯一真相。CPU 侧只拿一个输入用，不留副本。
//
//     硬件侧（捕获）：CPU 在**中断被接受的那一拍**给出 cpu_pc + iret_capture，
//       本模块在同一个 posedge 把它记下来。⚠ 这两个信号必须是**组合直通**的，
//       不能在 CPU 里先打一拍 —— cpu_2bus_ver.v 的 iret_addr 与 pcptr 的 data
//       本来就在同一个 posedge 更新，若再串一拍，跳转生效后立刻被中断时记下的
//       就是跳转**之前**的 fall-through，iret 会返回到分支的下一句。
//       回归：test-instr/autotest/run_iret_branch.sh。
//
//     软件侧（读写）：MMIO 0x3E0 可读可写。读 = 取被中断的 PC 存进 TCB；
//       写 = 换返回地址，下一次 iret 就落到那里 —— 这就是抢占式上下文切换
//       缺的那块（配合 iret 顺带清 isr_running / 重开中断，不需要新 opcode）。
//
//     回给 CPU：iret 微码的 abus_sel_iret_addr（bus_sel=2）与调试口 dbg_idx 0x18
//       都读本模块的 iret_addr 输出。
//
//     优先级：硬件捕获优先于软件写。两者同一拍**不可能**撞 —— iret_capture
//       要求 CPU 的 mc_mpc==0（正在取指），而软件写 0x3E0 是在执行 sw
//       （mc_mpc != 0）；且 iret_capture 蕴含 !isr_running，ISR 期间根本不会再
//       捕获，所以 ISR 里的软件写绝不会被覆盖。写死优先级只是防将来改成分级
//       中断时"静默丢现场"。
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
    output wire [31:0]		 isr_entry, // ISR 入口地址

    // 中断返回地址（寄存器本体在本模块，见文件头「iret_addr 的归属」）
    input wire [data_digits-1:0] cpu_pc,       // CPU 取指地址（**组合直通**）
    input wire			 iret_capture, // 中断被接受那一拍的单周期脉冲（组合）
    output reg [data_digits-1:0] iret_addr     // 返回地址寄存器；MMIO 0x3E0 读写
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
   // 附属寄存器区贴窗口顶部（见文件头的「地址分区」）
   localparam [15:0] iret_addr_off = 16'h03E0;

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
	   iret_addr <= 0;
	end // if (rst)
	else begin
	   // ---- 中断返回地址：硬件捕获优先，其次软件写（见文件头「优先级」）----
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
		       
		       16'h03E0: req_rdata <= iret_addr; //中断返回地址，可读可写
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
