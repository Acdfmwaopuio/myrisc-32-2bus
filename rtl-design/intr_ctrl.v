//=============================================================================
// intr_ctrl.v -- 中断控制器（触发脉冲 + 挂起标志），挂 0xFFFF_F000
//
// 时序约定（单沿化，2026-10-02）
// ---------------------------------------------------------------------------
//   本模块原来把"数据更新逻辑"放在 `always@(negedge clk)`，这是为了做
//   **同拍返回读数据**（主机在拉高 req_valid 的那个 posedge 之后半个周期就能
//   读到 req_rdata）。代价是模块里同时有 negedge 与 posedge 触发器，而它的
//   输出（irqs/intr_id/isr_entry）要进 CPU 核 —— 综合后出现
//   `soc.ic.irqs_DFFNRE_Q*.Q (negedge) → soc.cu.rf.u_ram.mem (posedge)` 这种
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
//                       ⚠ 0x10 的写是**直接置挂起**，绕过 isr_en/global_en：
//                         intr 立刻变高，CPU 下一个指令边界就进中断。用之前必须
//                         先配好该号的向量表项，否则 isr_entry=0 -> 跳 PC=0。
//                     0x14 isr_entry(R) / 0x18,0x1C **留空**
//     0x020 - 0x3DF   ISR 向量表 4*N_IRQ（现在 N_IRQ=16 -> 0x20..0x5F）
//     0x3E0 - 0x3FF   附属寄存器区（本模块里"不是控制器配置"的状态）
//                     0x3E0 iret_addr (R/W)      <- 第一个占用者
//                     0x3E4 iret_glb_en (R/W)    <- 第二个：下一次 iret 后的中断使能
//
//   分区规则是"按尺寸由谁决定分段"：控制块固定小、从低地址起；向量表尺寸
//   ∝ N_IRQ、紧跟其后向上长；附属寄存器固定但会陆续增补，**贴窗口顶部**，
//   这样加中断源和加附属寄存器都不会互相侵占。
//
//   ⚠ 控制块那 8 槽里，isr_en/isr_trig_type/irqs 各占**一个字**：N_IRQ<=32 时
//     一个 32 位字就装得下，超过 32 才需要加"高位字"。
//   ⚠ 本版取 **N_IRQ=16** 不是随手定的：向量表留在寄存器里时读 mux 成本随
//     N_IRQ 增长 —— 32 源在 20K 上会顶到 96% LUT4（实测 +4121 LUT4）。
//     16 源已覆盖现有全部 10 个源，并留 5 个空号。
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
//
// 中断使能的归属：`isr_global_en` 有两种写法（2026-10-06）
// ---------------------------------------------------------------------------
//   这是"加一根输入"而不是"让 iret 微码去写寄存器"的原因 —— 后者要给 iret
//   加一次内存总线写（新 abus/bbus 常量源 + 2~3 拍握手 + 微码工具链），
//   而这里微码一个字都不用动。
//
//     ① MMIO 0x00 写 1/0：**立刻**生效。老路径，保持不动。
//     ② iret：按 **iret_glb_en**（0x3E4）恢复，与 CPU 里 `isr_running <= 0`
//        同一个沿。
//
//   ① 的问题是"立刻生效" —— 软件必须在**马上就要进线程**的那个位置写它，
//   而那个位置永远是跳板（restore_tail / sched_start）里的一条指令，写下去
//   到 `iret` 之间敞着几拍。这几拍里来一次中断，intr_ctrl 会把
//   **跳板里的 PC** 当作线程的返回地址存进 TCB（iret 跳的是 iret_addr 这个
//   寄存器，不是帧里的 pc 槽），线程再被切回来就会从跳板中间接着跑 ——
//   极端情况记到的正是那条 `iret` 自己，PC 永久卡死在这个线程上。
//   实测与推导：threads/README.md §4、threads/kernel.s。
//
//   ② 没有这个问题：写 0x3E4 **只改一个"待生效值"**，此刻 isr_global_en
//   还是 0，中断根本不可能被受理 —— 什么时候写、写几条都随意。真正生效
//   推迟到 iret 那一拍，和恢复 PC 是同一条指令、同一个沿。
//
//   0x3E4 的**复位值是 1**（不是 0），因为 iret 的语义就是"返回之后中断是开的"：
//   能执行到 iret 的程序，isr_global_en 本来就是 1，所以"恢复成 1"对老程序
//   是恒等操作 —— 不写 0x3E4 的程序行为与从前完全一样。复位成 0 就错了：
//   第一次 iret 会把中断永久关掉，自己写 0x00 开中断的那批程序只能吃到一次
//   中断（`run_intr_cpu.sh` 就是这么红的）。
//   想把某个线程派成"关着中断跑"，就在它的 iret 之前把 0x3E4 写 0。
//=============================================================================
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
   // ⚠ `intr` 必须保持**组合**：它同时驱动 CPU 的 interrupt_pending 和
   //   iret_capture，而 iret_capture 必须与 interrupt_pending **同拍**
   //   （那一拍 pc_next 才是被打断指令的返回地址）。打一拍会把返回地址
   //   错成下一条指令 —— 回归 test-instr/autotest/run_iret_branch.sh 守这条。

   //========================================================================
   // isr_entry 打一拍：切断 irqs → 优先级编码 → 向量表 → CPU 的长组合路径
   //
   // 为什么"零中断延迟"（← 这是能加这一级的前提）
   // -----------------------------------------------------------------------
   //   CPU 的 interrupt_pending = (mc_mpc==0 && intr && !isr_running) 是**组合**的，
   //   但入口微码不是当拍执行的：mcode_ctrl_v2.v:85-86 在 interrupt_pending
   //   那一拍末尾才把 32'h00002003（入口微码）装进 **ctrl_signal 寄存器**，
   //   真正的入口微码（mcode_srcs/00-0-interrupted-ifetch：
   //   `alu_op_nop & abus_sel_isr_entry & pc_branch_en & pc_branch_j`）
   //   在**下一拍**才执行 —— isr_entry 就是在那一拍被采样的。
   //   所以这里天然空一拍，这一级寄存器正好填进去，中断响应 +0 拍。
   //
   // 附带好处
   //   isr_entry 原来组合自 irqs：入口微码执行期间若 irqs 变化（更高优先级
   //   中断到来 / 软件清标志），**向量会在微码执行中途改变**。打一拍后整段恒定。
   //
   // 只对 isr_entry 打拍，不动 intr_id
   //   intr_id 外部没有消费者（soc_v2/cpu_2bus_ver 里零引用），
   //   而且它正是 isr_entry 的上游 —— 让寄存器去切断 intr_id → isr_entry 这条边。
   //========================================================================
   // 无挂起时给 0（原来是 `intr_id[3]==0` 的 8 源 hack —— id=0xF 表示无效）。
   wire [31:0] isr_entry_comb = any_irq ? isr_addr[intr_id] : 32'h0;
   reg  [31:0] isr_entry_r;
   always @(posedge clk)
     if (rst) isr_entry_r <= 32'h0;
     else     isr_entry_r <= isr_entry_comb;
   assign isr_entry = isr_entry_r;

   integer i;

   //========================================================================
   // 优先级编码：**最低置位优先**（号小者优先级高，与 8051 的固定优先级同构）
   //
   //   16 源不用 16 级 if-else 链（那会成一条 16 级组合锥）。这里用"逐级
   //   缩半"的树：每一级先看低半有没有置位，没有就选高半 —— 共 4 级，比原来
   //   8 源的 8 级 if-else 链**更浅**。
   //
   //   无挂起时自然编码出 4'hF（15）—— 所以 irq_map.v 把 bit15 保留、不分配
   //   给任何源，15 就是"无中断"的返回码（读 0x10 拿到它 = IRQ_NONE）。
   //
   //   ⚠ `intr` 只由 `|irqs` 决定，**不要**让它依赖这里的编码结果：intr 要
   //     组合直达 CPU 的 interrupt_pending（iret 返回地址那一拍的正确性靠它），
   //     而编码结果只进向量表选择，后面已有 isr_entry_r 打一拍把锥切断。
   //========================================================================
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
	   // ⚠ 复位值是 **1**，不是 0：iret 的语义是"返回之后中断是开的"。
	   //   能执行到 iret 的程序，isr_global_en 本来就是 1（否则中断根本进不来），
	   //   所以"恢复成 1"对老程序是**恒等操作**；而复位成 0 会让第一次 iret
	   //   把中断永久关掉 —— 老程序（自己写 0x00 开中断那批）只能吃到一次中断。
	   //   真正做到"线程带不带中断"的选择权，是把 0x3E4 写成 0 再 iret。
	   iret_glb_en <= 1;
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

	   // ---- 中断使能：iret 按 iret_glb_en 恢复 ----
	   //   放在 case **之后** = 这一支优先。两者同一拍不可能撞：iret_restore
	   //   要求 mc_mpc==0（正在执行 iret），而软件写 0x00 是在执行 sw
	   //   （mc_mpc != 0）—— 和上面 iret_addr 那条「优先级」是同一个道理。
	   //
	   //   ★ 这一句与 CPU 里的 `isr_running <= 0` 是**同一个沿**：对软件来说
	   //     "恢复中断使能"和"跳回线程 PC"是一起发生的，中间不会露出几拍
	   //     可以被打断的窗口。这正是 mret / 异常返回替软件做的事 ——
	   //     在它之前，谁想开中断都只能自己写 0x00，而那一下到"真正进线程"
	   //     之间是敞着的（见 threads/README.md §4）。
	   //   ⚠ 要做到"同一个沿"，iret_restore 必须**组合直通**，不能打拍 ——
	   //     同 iret_capture，见 cpu_2bus_ver.v 的 assign。
	   if(iret_restore)
	     isr_global_en <= iret_glb_en;
	end // else: !if(rst)
     end

endmodule
