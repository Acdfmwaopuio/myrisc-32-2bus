//=============================================================================
// cpu —— 双总线（2-bus）微码 CPU 本体
//
// P3 改动（调试支持）：把"停机"从**门控时钟**换成**时钟使能**
// --------------------------------------------------------------------------
//   从前 soc_v2 给进来的是 `cpu_clk = clk | dbg_stop`，即"掐时钟"。换成 `ce`
//   之后 CPU 一直吃自由时钟 `clk`，`ce=0` 就是冻结。为什么必须换（doc §3.1b）：
//     1. 门控时钟是一个**新的时钟域**，断点比较器要跨它；
//     2. 门控结果必须推 BUFG，否则会 hold 违约（这块板子上真的出不了比特流）；
//     3. 致命的一条：`cpu_clk` 钳在 1 时 `~cpu_clk` 钳在 0，**没有任何边沿** ——
//        而 regf / pcptr 的写口都在那个沿上，"写一个寄存器"根本做不到。
//
//   ⚠ 逐拍等价性：`ce` 是 DM 在 `posedge clk` 打的寄存器。在某个上升沿把它撤成 0 时，
//     **那个上升沿照样发生**（块里读到的是沿前的旧值 1），紧跟的下降沿被冻住 ——
//     与门控时钟"钳在 1"完全一样。所以换 `ce` 是纯等价变换，
//     验收判据是 test-instr/autotest 的 IPC 表**逐位不变**。
//
//   ⚠ 正负沿都要盖住：本文件用 posedge（isr_running/alu_res/data_temp），
//     子模块里 regf/pcptr/instr_reg/mcode_ctrl 的 mpc/div32/mul32 用 negedge。
//     一个 ce 对两个沿都成立（它在整个周期内稳定），所以不用拆成两个。
//
//     （iret_addr 原来也在这个 posedge 名单里，2026-10-05 搬到 intr_ctrl.v 了 ——
//      见那边的文件头「iret_addr 的归属」。）
//
//   ⚠ rst 一律放在 ce 外面：复位必须无条件生效，否则"停机状态下复位"会复位不掉。
//=============================================================================
module cpu #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			    clk,rst,

     input			    intr,
     input [7:0]		    irq_lines,	  //中断接口
     input [data_digits - 1:0]	    isr_entry,	  // 中断入口

     //中断返回地址：寄存器本体在 intr_ctrl（见 intr_ctrl.v 文件头「iret_addr 的归属」）
     input [data_digits - 1:0]	    iret_addr_in, // 由 intr_ctrl 持有并回送（iret 微码 + 调试口读它）
     output wire [data_digits - 1:0] cpu_pc,	  // 取指地址，**组合直通**给 intr_ctrl
     output wire		    iret_capture, // 中断被接受那一拍（**组合**，不能打拍）
     output wire		    iret_restore, // iret 执行那一拍（**组合**，给 intr_ctrl 恢复中断使能）

    //handshake总线(自制),其中clk rst共用cpu本体的
    //对外接口
     input wire			    req_done,	  //外部请求传输完成脉冲
				    req_ready, //外部总线设备就绪
     input wire [data_digits - 1:0] req_rdata_in, //读数据
    //输出信号内外复用
     output wire		    req_we,	  // 写使能，低电平为读取
     output [data_digits - 1:0]	    req_addr,	  // 请求地址
     output [data_digits - 1:0]	    req_wdata,	  // 写数据
     output wire		    req_valid,	  // 请求有效
     output wire [data_bytes - 1:0] req_byte_en,  // 字节使能

    //-------------------------------------------------------------------------
    // 调试口（P3）。全部是**侧带**：不映射进内存图、不走总线。
    //   读：dbg_idx 选状态，dbg_val 组合输出 —— 零拍，停机期间读多少遍都一样。
    //   写：dbg_rf_we / dbg_pc_we 是**单拍脉冲**，靠 ce 只叫醒目标那一级
    //       （见下面 rf_ce / pc_ce），不会连累 mpc。
    //-------------------------------------------------------------------------
     input			    ce,		  // 时钟使能：0 = 冻结
     input [7:0]		    dbg_idx,	  // 状态索引（见 dbg_val 的 case）
     output reg [data_digits - 1:0] dbg_val,	  // 状态值
     input			    dbg_rf_we,	  // 写通用寄存器
     input [3:0]		    dbg_rf_wa,
     input [data_digits - 1:0]	    dbg_rf_wd,
     input			    dbg_pc_we,	  // 写 PC
     input [data_digits - 1:0]	    dbg_pc_val,
     input			    dbg_mcrst,	  // 复位微码时序
     // DM 正在**读**寄存器堆：把 regf 端口 A 的地址让给 dbg_idx。
     // 端口 A 是 rd1 与写口共用的那一个（BSRAM 只有两个物理读口）。
     // 注意这不等于"停机"—— RREG 允许在 CPU 跑着的时候发（doc §3.4）。
     input			    dbg_sel,

     // DM 访问 CSR 窗口（da 地址 0x20-0x2F = CSR 0-15）。见 doc/OPCODES.md 的 CSR 家族。
     //   dbg_csr_re：DM 正在**取** CSR 值。**必须限定在 DM 真正取数的那几个状态里**，
     //     不能只看 dbg_idx 的窗口 —— 否则 dbg_idx 停在 0x2x 时，别的状态会读到
     //     CSR 而不是它该读的那一项。
     //     （和 dbg_sel 同一个套路，见 tops/dbg/dbg.v 的 dbg_rf_re。）
     //     ⚠ 它**不再**顶掉指令侧的 csr_sel（2026-10-11）：CSR 译码抽成了
     //       csr_decode，调试侧走自己的 csr_rdata_dbg，号不再流经 CPU 数据通路。
     //   dbg_csr_we：DM 写 CSR 的单拍脉冲。⚠ 它**不进 cpu 的 ce**（见下面 ctx_r），
     //     所以这一拍除了那个 CSR 之外什么都不动。
     input			    dbg_csr_re,
     input			    dbg_csr_we,
     input [data_digits - 1:0]	    dbg_csr_wd,

     //-------------------------------------------------------------------------
     // 调试控制台（P3.5，doc/debug-system-design.md §3.8）
     //   软件用 `csrrw r0, rs, r0, 15` 往 CSR 15 写一个字符，DM 在旁边把它捞走、
     //   经调试 UART 发给主机；`csrr rd, r0, 15` 读 bit0 =「可以再写一个」。
     //   这里只做两件事：
     //     * 把**指令侧**的 CSR 写（csr_we / csr_sel / csr_d）原样引出给 DM，
     //       号是不是 15 由 DM 判 —— CPU 不新增任何关于"控制台"的知识；
     //     * 在 csr_decode 里加一个只读项 CSR_CON（值 = DM 的 con_ready）。
     //   CSR 15 的写在 CPU 内部本来就是"未实现号、忽略"，所以这一窗不改变任何
     //   已有行为的语义。
     //   ⚠ 这三个是**输出**，`!DBG` 时不能绑常量（见 soc_v2.v 与 doc §7）。
     //-------------------------------------------------------------------------
     input			    dbg_con_ready, // DM：上一个字符已被主机取走（1 = 可以写）
     output wire		    dbg_csr_iwe,   // 指令侧 CSR 写（= csr_we，电平）
     output wire [11:0]		    dbg_csr_iidx,  // 指令侧 CSR 号（= csr_sel）
     output wire [7:0]		    dbg_csr_iwd,   // 指令侧写数据低 8 位（= csr_d[7:0]）

     output [11:0]		    dbg_mpc,	  // 给 DM 的断点比较器
     // watchpoint 用的"微码想发的总线请求"——**仲裁之前**的三根。
     //   ⚠ 不要把仲裁后的 req_* 给 DM：那三根组合自 flush/总线协议，2026-11-09
     //     实测把 "ALU→flush→req_valid→slice.ready→调试状态口/DM 状态机" 连成
     //     62 级等效的锥（改前最差 26 级，post-place fmax 42.42→15.65MHz）。
     //   微码侧这几根是寄存器出来的（mctrl_signal / alu_res），短；语义也正好是
     //   "程序要访存"，取指预取事务天然不会出现在这里（不需要再排除预取）。
     output			    dbg_cpu_req_valid,
     output			    dbg_cpu_req_we,
     output [data_digits - 1:0]	    dbg_cpu_req_addr,
     output [data_digits - 1:0]	    dbg_past_pc
     );
   wire is_ifetch;
   
   // 注意：为了防止发生时钟竞争，在设计带有寄存器的组件时候应该注意：
   // 状态更新和数据更新应该分别发生于时钟的上升和下降沿

   wire [31:0] abus, bbus, alu_res_comb;
   wire [3:0]  abus_sel, bbus_sel;
   reg [31:0]  alu_res;
   
   // 子模块内部信号的显式声明，替代原有的层次引用(mc.step、au.done 等)
   wire [7:0]  mc_opcode;
   wire [11:0] mc_mpc;
   wire [31:0] mc_ctrl_signal;
   wire [31:0] pc_pointing;
   wire        alu_done;
   wire [3:0]  alu_operate;   // 2026-10-18 收回 4 bit（见 alu.v / bitmap 注释）
   wire        alu_RZF, alu_PQF, alu_GTF, alu_LTF, alu_GQF, alu_LQF;
   wire [31:0] ir_instruct_out;
   wire [7:0]  id_opcode;
   wire [3:0]  id_rdr, id_rs1, id_rs2;
   wire [31:0] id_simm32, id_uimm32;
   wire [31:0] rf_rd1, rf_rd2, rf_regV;
      
   reg [data_digits - 1:0] req_rdata;

   // ---- 取指预取（2026-11，见 rtl-design/instr_prefetch.v）----
   //   这三个是"微码侧"看到的东西：缓冲状态 / 缓冲里的字 / 本主机事务完成。
   //   提前声明是因为 mc_wait_signals 和 instr_reg 在下文先用到它们。
   wire        pref_valid;      // 指令缓冲有字
   wire [31:0] pref_data;       // 指令缓冲里的字（写 IR 的数据源）
   wire        cpu_done;        // 本主机的事务完成（仲裁器已按归属门控）

   reg	      isr_running;
      
   /*
    正常运行：isr_running = 0;intr = 0;
    发生中断：isr_running = 0;intr = 1;
    陷入中断：isr_running = 1;intr = 1;
    当前ISR执行完毕：opcode = iret,isr_running = 1; 
    然后返回正常运行状态或者执行下一个ISR
     */
 wire interrupt_pending = //取指令时进行中断检测
      mc_mpc == 0 && intr && !isr_running;
   
   // ---- 中断返回地址：本体已搬到 intr_ctrl.v（2026-10-05）----
   //   本文件不再持有 iret_addr。这里只做两件事：
   //     * 把**当前取指地址**和**"中断被接受那一拍"的脉冲**组合直通给 intr_ctrl，
   //       由它寄存 —— 这样寄存器和 MMIO 0x3E0 只有一个真相。
   //     * 把 intr_ctrl 的那个寄存器当输入用：iret 微码（bus_sel=2）和调试口
   //       dbg_idx=0x18 都读 iret_addr_in。
   //
   //   ⚠ 这两个输出必须是**组合直通**，绝不能在 CPU 里先打一拍：打一拍会让
   //     iret_addr 永远慢一代，跳转生效后立刻被中断时记下的是跳转**之前**的
   //     fall-through。
   //   ⚠ 但"直通 pc_pointing 的**当前值**"同样不对 —— 见下面 pc_next 那一段：
   //     改写 PC 的微指令就是该指令的最后一条，mpc 紧跟着回 0，于是"分支生效"
   //     和"中断可被接受"落在同一拍；这一拍 intr_ctrl 采到的 pc_pointing 还是
   //     分支的 fall-through。正确值是 pcptr **即将写入**的那个值。
   //     回归：test-instr/autotest/run_iret_branch.sh（专门守这条）。
   //   ⚠ `& ce` 是为了保持原来 `else if (ce)` 的语义：调试停机时 mpc 冻结、
   //     可能正好停在 0，不门住的话那一拍会每拍重复捕获。
   assign iret_capture = interrupt_pending & ce;
   
   localparam opcode_iret = 8'h50;
   
   wire iret_pending = mc_opcode == opcode_iret && 
	mc_mpc == 0;

   // iret 那一拍的单周期脉冲，给 intr_ctrl 用来"随 iret 恢复中断使能"。
   //   ⚠ 与 iret_capture 一样必须**组合直通**：intr_ctrl 要在同一个沿把
   //     isr_global_en 换成现场里的值，晚一拍就晚一拍生效 —— 那就等于又
   //     回到"开中断"和"进线程"之间敞着几拍的老问题。
   //   ⚠ `& ce` 同理：调试停机时 mpc 冻结、可能正好停在 0，不门住会每拍重复恢复。
   assign iret_restore = iret_pending & ce;
   
   // ⚠ 非阻塞（2026-10-05）：iret_capture = interrupt_pending & ce 现在是**组合**
   //   输出、要被另一个模块（intr_ctrl）在同一个 posedge 采样。若这里还用阻塞
   //   赋值，isr_running 的新值会在 active 区里对别的模块可见 —— 谁先执行完全
   //   不可控，跨模块同沿采样就成了竞争。写成 `<=` 后，"中断被接受那一拍
   //   isr_running 仍是 0"这个语义由寄存器本身保证，与执行顺序无关。
   //   （这正是 regf.v / intr_ctrl.v 那批单沿化在做的事：把"沿上寄存"写明确。）
   always@(posedge clk)
     if(rst)
       isr_running <= 1'b0;
     else if (ce) begin
       if(iret_pending)
	 isr_running <= 1'b0;
       else if(interrupt_pending)
	 isr_running <= 1'b1;
     end
   
   //IF-DE-EX-MA-WB
   
   //微码控制信号定义文件
`include "mctrl_signal_bitmap_v2.vh"

   // 读数据按**微码字节使能**掩码（这个窗口语义由设备侧的适配器保证）。
   //   ⚠ 用的是 mctrl_req_byte_en（微码的意图），不是模块输出的 req_byte_en ——
   //     后者现在是仲裁后的总线信号，取指事务期间它是 4'hF，与本笔 load 无关。
   always@(*)begin
      req_rdata[7:0]   = mctrl_req_byte_en[0] ? req_rdata_in[7:0]   : 0;
      req_rdata[15:8]  = mctrl_req_byte_en[1] ? req_rdata_in[15:8]  : 0;
      req_rdata[23:16] = mctrl_req_byte_en[2] ? req_rdata_in[23:16] : 0;
      req_rdata[31:24] = mctrl_req_byte_en[3] ? req_rdata_in[31:24] : 0;
   end

   // 取指公操作的字序（与 mcode_srcs/00-0-ifetch-public-operate-nop 一致）：
   //   mpc0 等缓冲 + 写 IR / mpc1 pc+=4
   localparam [11:0] IF_LAST_MPC = 12'd1;   // 最后一字：pc+=4，也是调试停机点

   // 微码入口表的数据源（din）：
   //   取指公操作**最后一字**那一拍，IR 正在被写（ir_we 同拍生效），拿 id_opcode
   //   会译码到**上一条指令**；所以这一拍直接取**指令缓冲里的字**的低 8 位。
   //   缓冲字在弹出后仍保持到下一次取指完成（≥4 拍余量），完全够。
   //   其余拍照旧用 IR 的译码（指令体都靠它）。
   wire [7:0] mc_din = (mc_mpc == IF_LAST_MPC) ? pref_data[7:0] : id_opcode;

   //micro prgram controller
   //  取指预取后，总线 done 要按**仲裁归属**门控：预取事务的 done 不能推进微码。
   //  wtype_bus_ready 那一位现在**绑 0**：取指预取之后没有任何微码字再用它
   //  （原来只有取指公操作的 b0/b2 用）。绑 0 不是为了省事，是为了断掉
   //  `bus_reg_slice.u_req_ready → mcode_ctrl.mpc` 这条跨协议的长锥
   //  （u_req_ready 组合自 u_req_valid，而 u_req_valid 现在是仲裁后的信号）。
   //  哪天有微码字要用它，把这里换回 req_ready 即可，别忘了一起复核那条锥。
   wire [7:0]	    mc_wait_signals = {          
						 1'b0,        //wtype_stop 主动卡死
						 2'b0,        //rsv
						 pref_valid,  //wtype_pref_valid：指令缓冲有字（取指预取）
						 alu_done,    //alu done
						 cpu_done,    //本主机的总线事务完成
						 1'b0,        //wtype_bus_ready（无使用者，见上）
						 1'b1         //wtype_nowait  
						 };

   //指令执行：1 公操作,取操作码(opcode = 0, step = 0...) 
   // 2 执行：(opcode = <opcode>, step = 0,公操作完成取指的时候重置step) ->
   //3 (opcode = <opcode>, step = <finish>)下一步状态重置为 公操作
   mcode_ctrl_v2 mc(.clk(clk),
		 .rst(rst), //完全重置，包括保存的微码
		 .ce(ce),
		 .dbg_mcrst(dbg_mcrst),
		 .wait_sig_num(mc_wait_signum),
		 .wait_signals(mc_wait_signals),
		 .nrst(mctl_nrst), //主动或被动(防卡死)设置为新的opcode
		 .din(mc_din),
		 .ctrl_signal(mc_ctrl_signal),
		 .opcode(mc_opcode),
		 .mpc(mc_mpc),
		 .interrupt_pending(interrupt_pending)
		 );
   assign is_ifetch = mc_opcode == 0;
   
   //IF stage
   
   //pc pointer   
   //assign branch signs: 
   wire [7:0]		 branch_signs =
			 //blez,  bgez,   bz,     blt,    bgt,    bne,     beq,    j 
			 {alu_LQF, alu_GQF, alu_RZF, alu_LTF, alu_GTF, ~alu_PQF, alu_PQF, 1'b1};
   wire			 pc_branch = branch_signs[pc_branch_type];
   //数据暂存寄存器
   reg [31:0] data_temp [0:1];
   wire [31:0] dtmp0 = data_temp[0],
	       dtmp1 = data_temp[1];
   
   wire	       branch_happen = pc_branch && pc_branch_en && (pc_branch_type != 0);
   
   //pc分支偏移由alu运算结果决定，现在pc本体设为只支持绝对偏移跳转
   //需要注意的是，pc指向会被强制对齐
   //
   // ⚠ pcptr 从前接的是 `~clk`（"取反时钟"）。现在直接接自由时钟 `clk`，
   //   模块内部把 `posedge ~clk` 改写成 `negedge clk` —— 沿完全相同。
   //   ce_pc 在停机期间由 dbg_pc_we 单独放一拍，这就是 SET_PC。
   wire pc_ce = ce | dbg_pc_we;
   pcptr pc(.clk(clk),
	    .rst(rst),
	    .ce_pc(pc_ce),
	    .dbg_pc_we(dbg_pc_we),
	    .dbg_pc_val(dbg_pc_val),
	    .branch_sign(pc_branch),
	    .branch_offset(branch_happen ? dtmp0 : alu_res_comb),
	    .branch_en(pc_branch_en),
	    .pointing(pc_pointing)    
	    );

   //--------------------------------------------------------------------------
   // iret_addr 的捕获源：pcptr **这一拍即将写入**的值，而不是 pc_pointing 的当前值
   //
   //   为什么两者不一样：中断只在 mpc==0（指令边界）被接受，而"改写 PC"的那条
   //   微指令就是该指令的**最后一条** —— mpc 紧跟着就回到 0。也就是说
   //   「分支生效」和「中断可以被接受」**落在同一拍**。这一拍上：
   //
   //     * pcptr         把 data 写成 branch_offset（分支目标）
   //     * intr_ctrl     采 iret_addr
   //
   //   两个都是同一沿上的触发器，各自采到的是**沿前的旧值**。pcptr 采的是
   //   组合输入 branch_offset，没问题；而 iret_addr 若采 pc_pointing，拿到的
   //   就是**分支的 fall-through** —— iret 返回到分支的下一句，分支等于没发生。
   //
   //   板上现象：回边用条件分支的循环会被定时器中断提前打断（跑不到指定圈数），
   //   回边用无条件 jal 的循环完全正常。完整定位见 threads/README.md。
   //
   //   ⚠ 曾经这里是 `assign cpu_pc = pc_pointing;`，而 pcptr 用的是阻塞赋值
   //     `data = ...`：iverilog 里阻塞赋值在 active 区当场生效，intr_ctrl 的
   //     非阻塞采样读到的是**刚写进去的新值**，于是仿真里一切正常、综合出来的
   //     硬件却丢分支 —— run_iret_branch.sh 因此在相当长时间里是"假 PASS"。
   //     现在 pcptr 已改成非阻塞（仿真=综合），这里也改成组合算出下一值。
   //
   //   ⚠ 判据必须和 pcptr 那条 `data <= ...` **逐字一致**（同样用
   //     branch_sign / branch_en / branch_offset 这几个表达式），否则又会跑偏。
   //     对齐要求也一样（pcptr 写之前会 & ~3）。
   //--------------------------------------------------------------------------
   wire [31:0] pc_next = (pc_branch && pc_branch_en)
			   ? (branch_happen ? dtmp0 : alu_res_comb)
			   : pc_pointing;
   assign cpu_pc = pc_next & ~32'h3;

   // 取指最后一拍锁存本指令地址：此刻 pc_pointing 尚未自增，正是该指令的地址
   //   ⚠ 取指公操作是 mpc 0..1（2026-11 取指预取，压到 2 个字）：mpc==0 是
   //     等缓冲+写 IR 那一拍，下一拍 mpc==1（pc+=4）在它的 posedge 才改 PC。
   //     这个下标与 mcode_ctrl_v2 的 get_instr_opcode（mpc==1）和 dbg.v 的
   //     停机点（dbg_mpc==1）是同一组字序，改一处必须全改。
   reg [31:0] past_pc;
   always@(posedge clk)
     if(rst) past_pc <= 0;
     else if (ce) begin
       if(mc_mpc == 0) past_pc <= pc_pointing;
     end
   assign dbg_past_pc = past_pc;
   assign dbg_mpc = mc_mpc;
   // watchpoint 用：微码侧的请求意图（仲裁前）。见端口列表那段的理由。
   assign dbg_cpu_req_valid = mctrl_req_valid;
   assign dbg_cpu_req_we    = mctrl_req_we;
   assign dbg_cpu_req_addr  = alu_res;

   //========================================================================
   // 取指预取（2026-11，见 rtl-design/instr_prefetch.v）
   //   flush 判据：
   //     * 分支/跳转生效：`pc_branch && pc_branch_en`。**中断被接受那一拍也走
   //       这里** —— 控制器在那拍把控制字强制成 0x2003（abus_sel=isr_entry +
   //       pc_branch_en），所以 pc_next 天然等于 isr_entry，不需要第二条判据。
   //     * 调试 SET_PC：pcptr 单独写，pc_next 反映不出来。
   //     * 停机恢复（ce 的 0→1 沿）：DM 可能在停机期间改过程序内存，缓冲会过时。
   //       一条"恢复即丢"就够，不需要新增"DM 写了内存"的侧带。
   //   ⚠ 主机口仲裁在这里面：微码的 req_* 和预取的取指请求共用一根口，
   //     模块输出才是真正的 req_*（CPU 优先）。
   //========================================================================
   reg         ce_q;   // 不门控 ce：停机期间也要走，才能检测恢复沿
   always@(posedge clk)
     if (rst) ce_q <= 1'b0;
     else     ce_q <= ce;

   // 从指令缓冲弹出一个字：**硬布线成"IR 真正被写"这一拍**（pref_pop = ir_we），
   //   不占微码控制位（bit12 仍空着）。
   //   ⚠ ir_we 在全微码里**只有取指公操作这一处**用（其余指令都不写 IR），
   //     所以它等价于"取指公操作的 b0 那一字"，不怕误触发。
   //   ⚠ 为什么不是"mpc==0"硬布线：b0 可能因为等缓冲而原地停好几拍，那边沿
   //     会来很多次 —— 缓冲刚取回字的那个 posedge 里 IR 拿到的是**旧值**，
   //     弹出却会把新字清掉。用 ir_we 这一级（配合模块内部的 buf_valid）就
   //     天然只落在"IR 真正吃进这个字"的那一拍上：停等期间 buf_valid=0 不弹，
   //     取回后那一拍 buf_valid=1、IR 同拍吃进新值，两边对齐。
   wire        pref_pop          = ir_we;

   // ⚠ "分支生效"必须排除取指公操作的最后一字：那一字就是 `end_instruct`
   //   （pc+=4，靠 alu_op_add + abus_sel_pc + pc_branch_j 实现的），
   //   它同样会拉起 pc_branch_en。不排除的话**每条指令都会 flush 一次**，
   //   把刚取回来的下一条指令丢掉、把在途的取指作废 —— 实测 CPI 从 6 掉到 12。
   //
   //   ⚠ 判据不能用当前的 `mc_mpc`：**mcode_q（控制字）比 mpc 晚半拍**。
   //   mpc 在 negedge 更新、控制字在 posedge 采样，于是"控制字是最后一字"的
   //   整个区间里，mpc 已经先一步变成下一条指令的入口了 —— 用 mc_mpc 判断会
   //   在最后一字的后半拍误判成"分支生效"（就是这条 bug，症状：每条指令都
   //   flush 一次，CPI 从 6 掉到 12）。
   //   所以抓一份"这个控制字对应的 mpc"：它在同一个 posedge 采样，与控制字
   //   严格对齐。
   reg [11:0]  mpc_at_ctl;
   always@(posedge clk) mpc_at_ctl <= mc_mpc;
   wire        if_last_word   = (mpc_at_ctl == IF_LAST_MPC);
   //   ⚠ 判据是"取指公操作**自己**的 pc+=4"，也就是"最后一字 且 mctl_nrst=1"。
   //   **中断的强制字（0x2003）也带 pc_branch_en，而它的 mctl_nrst=0**（它要靠
   //   nrst=0 把 mpc 打回 0 重新取指）。压到 2 字之后强制字正好落在最后一字上，
   //   如果只排除"最后一字"就会把**中断**的 flush 一起漏掉 —— ISR 会拿到
   //   缓冲里那条"fall-through"的旧指令（在途的取指也是按顺序地址发的）。
   //   现有 tb 没有踩到这一拍（属潜在坑），两字布局下这条判据必须写对。
   wire        branch_taken   = pc_branch && pc_branch_en
                                && !(if_last_word && mctl_nrst);
   // 交给预取引擎的"本拍控制字会改 PC 吗"——**只看控制字**（pc_branch_en /
   //   mctl_nrst / if_last_word 都是寄存器或 2:1 mux 出来的），**不看 flush**
   //   （flush 组合自 ALU 的 flag，会拉出 62 级等效的锥，见 instr_prefetch.v）。
   //   取指公操作自己的 end_instruct（mpc==最后一字 且 nrst=1）要**排除**：
   //   那只是 pc+=4，不是跳转，没必要为此推迟预取（否则每条指令白丢 1 拍，
   //   实测 CPI 6.00 → 7.00）。
   wire        pc_change_word = pc_branch_en && !(if_last_word && mctl_nrst);
   wire        pref_flush       = branch_taken | dbg_pc_we | (ce & ~ce_q);
   wire        pref_flush_pc_en = branch_taken | dbg_pc_we;
   wire [31:0] pref_flush_pc    = dbg_pc_we ? (dbg_pc_val & ~32'h3)
                                            : (pc_next & ~32'h3);

   instr_prefetch pref (
      .clk(clk), .rst(rst), .ce(ce),
      .flush(pref_flush), .flush_pc_en(pref_flush_pc_en), .flush_pc(pref_flush_pc),
      // "本拍控制字会改 PC"：用它（而不是 flush）门预取，理由见 instr_prefetch.v
      .branch_word(pc_change_word),
      .pref_valid(pref_valid), .pref_data(pref_data), .pref_pop(pref_pop),
      .cpu_want(mctrl_req_valid), .cpu_addr(alu_res), .cpu_wdata(bbus),
      .cpu_we(mctrl_req_we), .cpu_byte_en(mctrl_req_byte_en),
      .cpu_done(cpu_done),
      .req_valid(req_valid), .req_we(req_we), .req_addr(req_addr),
      .req_wdata(req_wdata), .req_byte_en(req_byte_en),
      .req_ready(req_ready), .req_done(req_done), .req_rdata(req_rdata_in)
      );

   //instruction_register
   instr_reg ir(.clk(clk),
		.rst(rst),
		.ce(ce),
		.we(ir_we),
		.din(pref_data),
		.instruct_out(ir_instruct_out)
		);

   //DE stage
   //instr decd
   instruction_decoder id(.instruct(ir_instruct_out),
			  .use_rdr_or_rs2(imm_use_field),
			  .opcode(id_opcode),
			  .rdr(id_rdr),
			  .rs1(id_rs1),
			  .rs2(id_rs2),
			  .simm32(id_simm32),
			  .uimm32(id_uimm32)
			  );
    
   //EX stage
   
   //regfile 写入数据由alu运输结果决定
   //
   // 调试写口（P3）：dbg_rf_we 为 1 时整条写通路（wa/wd/we）都切给 DM。
   //   rf_ce = ce | dbg_rf_we —— 停机期间只有这一拍让 regf 更新，
   //   而 mcode_ctrl 的 ce 仍然是 0，所以 mpc 不会跟着动。
   // ⚠ regf 已换成双口 BSRAM（2026-10-09，见 regf.v 顶部）：只剩两个物理读口，
   //   所以调试读口不再单独存在 —— DM 读寄存器堆时用 dbg_sel 把端口 A 的
   //   地址让给 dbg_idx。
   //   旧的"第三个组合读口 + 8 个 RAM16SDP4"方案见 doc §3.4 与 git 历史。
   wire [3:0]  rf_wa  = dbg_rf_we ? dbg_rf_wa : id_rdr;
   wire [31:0] rf_wd  = dbg_rf_we ? dbg_rf_wd : alu_res_comb;
   wire        rf_we_eff = dbg_rf_we ? 1'b1 : rf_we;
   wire        rf_ce  = ce | dbg_rf_we;

   //--------------------------------------------------------------------------
   // CSR 文件 —— `csrr` / `csrrw`
   //
   //   访问形状（两条指令共用）：
   //     字0：`alu_op_add & abus_sel_rd2 & bbus_sel_simm12 & dtmp_we`
   //          → data_temp[0] = R[rs2] + sext12(offset)  ← 这就是 CSR 号
   //     字1：`alu_op_nop & abus_sel_csr & [bbus_sel_rd1 &] rf_we [& csr_we]`
   //          → abus = csr_rdata（读），bbus = R[rs1]（写数据）
   //
   //   为什么分两拍、不装专用加法器：`alu_operate` 一个字只能一个值，没法同拍
   //   既算号又直通读数据。**复用 ALU** 让每一拍的逻辑长度都不超过现有最长路径
   //   （实测 60.05 MHz / 16.65 ns vs 周期 16.67 ns，余量≈0，不适合再造新长路径）。
   //   代价是每次 CSR 访问多一拍 —— 一次上下文切换 ≈170 拍里 3 次访问 ≈ 2%。
   //   若以后测出余量，可以换成专用加法器把它压回一拍，指令编码不用变。
   //
   //   控制字 bit 31 = csr_we：**1 = 写，0 = 读**。读那一侧不由它选通 ——
   //   把总线选到 14 号源就是读（见 mctrl_signal_bitmap_v2.vh 的说明）。
   //
   //   存储：目前只有 CSR 0 = CTX（寄存器组号，5 位）。它同时是 regf 的 BSRAM
   //   地址高位（见 regf.v 顶部「上下文维度」），所以必须住在核里、紧挨着 regf。
   //   其余号一律**读 0**：宁可读 0，不能读 x。
   //
   //   ⚠ 未实现的号不报错、不回绕提示：号是算出来的，越界就是读 0。
   //     不要加"非法 CSR 号"守卫 —— 守卫本身要进地址通路，而且这条指令会
   //     变成谁都不敢用的东西。
   //   ⚠ 还没搬进来的：EPC（iret_addr，现在在 intr_ctrl 的 MMIO 0x3E0）和
   //     ENTRY（isr_entry）。搬它们是一次断代（要动 intr_ctrl 的 MMIO 入口和
   //     dbg_idx 0x18），等 CSR 表长到 3–4 项时统一做。
   //--------------------------------------------------------------------------
   localparam CTX_BITWIDE = 5;
   localparam CSR_CTX      = 12'h000;
   // CSR 15 = 调试控制台（P3.5）。**只读**那一侧有意义：bit0 = 可以再写一个字符。
   //   写方向不进 CSR 存储（写在 CPU 内部仍是"未实现号、忽略"），由 DM 从
   //   csr_we / csr_sel / csr_d 那三根侧带线上捞走 —— 见 dbg_csr_i* 端口。
   localparam CSR_CON      = 12'h00F;

   // 存储本体。声明要排在下面两处调用（csr_decode 的实参）之前。
   reg [CTX_BITWIDE-1:0] ctx_r;

   // 唯一一份 CSR 译码：号 → 值。
   //   ⚠ 为什么是 function，而不是把"当前号"做成一根指令/调试共用的 csr_sel 线
   //   （2026-10-11 改）：
   //     共用线意味着要在 csr_sel 上做一个"指令号还是调试号"的 mux，而这个 mux
   //     的 select 只能来自 DM 的 pst（组合信号）。于是形成一条 DM→CPU→DM 的
   //     组合环：
   //         dm.pst → dbg_csr_re → csr_sel → csr_rdata → CPU 总线
   //                → dbg_val(=dbg_state) → dm.byte_sel → dm.s_cur
   //     它成了全设计最长锥（结构化 26 级，改之前是 21 级；把 `bus[14]` 一断
   //     就塌回 21 —— 说明整条都寄生在那条总线绕行上）。拆成 function 之后，
   //     两个调用点各拿各的号，**译码仍然只有一处**（加 CSR 只改这个 case），
   //     而调试号不再流经 CPU 的数据通路，环就断了。
   //   ⚠ 加 CSR 时只改这一个 case。调试口跟着自动变，不会出现"加了 CSR 却忘了
   //     调试口、调试器静默读到 0"。
   //   ⚠ 存储值必须当**参数**传进来（ctx），不能在函数体里直接读 ctx_r：
   //     function 在 continuous assign 里被调用时，iverilog 不会把"只在函数体
   //     内部读到的信号"加进那条 assign 的敏感表。于是 csr_rdata 只在 csr_sel
   //     变化时才求值，ctx_r 变了它不跟着动 —— 实测表现是 csrr 读回 X（开机时
   //     ctx_r 还是 X，那一次求值被冻住）或者读到上一次的旧组号。当参数传，
   //     它就落进表达式的敏感表里了。综合侧没有任何区别。
   //   ⚠ `automatic` 也是必要的：下面两个调用点是并发的，静态 function 的
   //     局部变量/返回值是全局共用的，两次调用会互相踩。
   //   ⚠ con_rdy 也必须当参数传：它是 DM 的寄存器（不是本模块内部信号），
   //     同样有上面那条"敏感表"问题。传进来之后，指令侧和调试侧都拿同一份译码，
   //     不会出现"加了 CSR 却忘了调试口"。
   function automatic [31:0] csr_decode;
      input [11:0] idx;
      input [CTX_BITWIDE-1:0] ctx;
      input            con_rdy;
      begin
         case (idx)
           CSR_CTX: csr_decode = {{(32-CTX_BITWIDE){1'b0}}, ctx};
           CSR_CON: csr_decode = {31'h0, con_rdy};
           default: csr_decode = 32'h0;
         endcase
      end
   endfunction

   // 指令侧：号由第一个微码字算出（data_temp[0] = R[rs2] + sext12(offset)）。
   wire [11:0] csr_sel   = data_temp[0][11:0];
   wire [31:0] csr_rdata = csr_decode(csr_sel, ctx_r, dbg_con_ready);
   wire [31:0] csr_d     = bbus;                 // CSR 写数据，走 B 总线（R[rs1]）

   // 调试侧：号取 dbg_idx 的低 4 位（窗 0x20-0x2F = CSR 0-15）。
   //   ⚠ 与指令侧**不共用**那条号线 —— 共用就会把 dm.pst 组合地带进 CPU 通路，
   //     理由见上面 csr_decode 的注释。
   wire [11:0] csr_sel_dbg   = {8'h0, dbg_idx[3:0]};
   wire [31:0] csr_rdata_dbg = csr_decode(csr_sel_dbg, ctx_r, dbg_con_ready);

   // 把指令侧的 CSR 写原样引给 DM（调试控制台用）。三根都是已有的 wire，只是
   // 多一个扇出；号是不是 CSR_CON 由 DM 判，CPU 不参与。
   //   ⚠ 别在这里做 `csr_sel == CSR_CON` 的过滤：那会把"什么号算控制台"变成
   //     两份真相（CPU 一份、DM 一份）。
   assign dbg_csr_iwe  = csr_we;
   assign dbg_csr_iidx = csr_sel;
   assign dbg_csr_iwd  = csr_d[7:0];

   // simm12：`instr[31:20]` 单独当成一个有符号 12 位数（从 bit31 符号扩展）。
   //   没有现成的 decoder 输出能给出它 —— id_simm32 把 [31:20] 当成**16 位**
   //   立即数的高 12 位（低 4 位在 rs2），id_uimm32 又把 [31:12] 左移了 12 位。
   //   所以直接切原始指令字。
   //   ⚠ 名字是通用的，不是 CSR 专用：它描述的是"哪一段立即数"，不是"谁在用"。
   //     任何想用 12 位有符号立即数、同时把 rs2 留作基址的指令都可以选它。
   //   ⚠ 它是 instr[31:20] 这一**独立** 12 位段的符号扩展；**不是** simm16 的低
   //     12 位（那一段是 {instr[27:20], rs2}）。
   wire [31:0] simm12    = {{20{ir_instruct_out[31]}}, ir_instruct_out[31:20]};

   // ⚠ 调试写在同一个沿、同一个 always 里，但**不经过 cpu 的 ce**：
   //   dbg_csr_we 不进 cpu_ce（见 tops/dbg/dbg.v），所以停机期间写一个 CSR
   //   只动这一个寄存器，mpc / alu_res / data_temp 一概不动。
   //   （regf 那条 dbg_rf_we 是相反的做法：它会把 cpu_ce 拉高一拍，然后靠
   //     rf_ce 单独放行 —— 对 CSR 没必要，也就不去动 cpu_ce。）
   // ⚠ 两个分支用**不同的号**：指令侧 csr_sel（data_temp[0]），调试侧 csr_sel_dbg
   //   （dbg_idx[3:0]）。dbg_csr_we 是寄存器脉冲，所以调试写这条路本来就不带
   //   组合环；顺着它用 csr_sel_dbg 只是不和指令侧抢那根线。
   always@(posedge clk)
     if(rst) ctx_r <= {CTX_BITWIDE{1'b0}};
     else if (ce | dbg_csr_we) begin
        if (dbg_csr_we) begin
           if (csr_sel_dbg == CSR_CTX)
             ctx_r <= dbg_csr_wd[CTX_BITWIDE-1:0];
        end else if (csr_we && csr_sel == CSR_CTX) begin
           ctx_r <= csr_d[CTX_BITWIDE-1:0];
        end
     end

   regf rf(.clk(clk),
	   .rst(rst),
	   .ce(rf_ce),
	   .ctx(ctx_r),
	   .ra1(id_rs1),
	   .ra2(id_rs2),
	   .wa(rf_wa),
	   .we(rf_we_eff), 
	   .regA(dbg_idx[3:0]),
	   .dbg_sel(dbg_sel),
	   // DM 当前只读"当前组"。等调试口有组索引了再改成 DM 送来的值。
	   .dbg_ctx(ctx_r),
	   .regV(rf_regV),
	   .wd(rf_wd),
	   .rd1(rf_rd1),
	   .rd2(rf_rd2)
	   );
    
   //alu

   always@(posedge clk)
     if (ce) alu_res = alu_res_comb;

   // ALU flag 快照（6 位，位序与调试口 0x16 一致）。只给调试口看，alu.v 不动。
   //
   // 为什么要单独存一份：RZF/GTF/... 是 alu.v 里 assign 出来的**纯组合**信号，
   //   它依赖 p1/p2 <- abus/bbus <- bus <- req_rdata <- 北桥应答。而停机期间
   //   req_rdata 是**活的**（DM 正用 REGDMP 发总线事务），所以 0x16 原来读到的
   //   不是"上一笔运算的 flag"，而是拿当拍总线回读当操作数现算出来的值 —— 对
   //   调试器没有意义；而且这条链一路串到北桥译码、设备回读，是整个设计里最长
   //   的一条组合路径。
   // 为什么跟 ce 而不是无条件寄存：与紧邻的 alu_res 同一拍、同一使能，停机时一起
   //   冻结 —— 正好就是 0x16 想要的"静止值"，多读几次还复现得出来。
   // ⚠ alu.v 的 flag 本身**不能**打拍：它在上面 branch_signs 里同拍参与分支判定
   //   （pc_branch = branch_signs[pc_branch_type]），打拍会让每条分支多一拍。
   reg [5:0] alu_flags;
   always@(posedge clk)
     if (rst)     alu_flags = 6'b0;
     else if (ce) alu_flags = {alu_LQF, alu_GQF, alu_LTF, alu_GTF, alu_RZF, alu_PQF};

   alu au(.param_in_1(abus),
	  .param_in_2(bbus),
	  .clk(clk),
	  .rst(rst),
	  .ce(ce),
	  .result(alu_res_comb),
	  .operate(alu_operate),
	  .done(alu_done),
	  .RZF(alu_RZF),
	  .PQF(alu_PQF),
	  .GTF(alu_GTF),
	  .LTF(alu_LTF),
	  .GQF(alu_GQF),
	  .LQF(alu_LQF)	  
	  );

   always@(posedge clk)
     if (rst) begin
       data_temp[0] = 0;
       data_temp[1] = 0;
     end else if (ce) begin
       if(is_ifetch)begin
	 data_temp[0] = 0;
	 data_temp[1] = 0;
       end else if(dtmp_we)
	 begin
	   //第一个用于通用的数据暂存，第二个用于暂存b总线数据
	   data_temp[0] = alu_res_comb;
	   data_temp[1] = bbus;
	 end
     end
   
   //MA stage
   //  ⚠ req_addr / req_wdata / req_valid / req_we / req_byte_en 现在**由上面的
   //    instr_prefetch 仲裁器驱动**（取指预取和微码共用同一根主机口，CPU 优先）。
   //    微码侧仍然只是"我想发一笔事务"（mctrl_req_*），由仲裁器决定什么时候真正
   //    抬 valid —— 这样数据访存和后台取指不会撞在同一拍上。

   wire [3:0] bus_sel[1:0];
   assign bus_sel[0] = abus_sel;
   assign bus_sel[1] = bbus_sel;

   reg [31:0] bus[1:0];
   integer    i;
   always @(*) 
     for (i = 0; i < 2; i = i + 1) 
       case (bus_sel[i])
         0: bus[i] = 32'b0;
	 default: bus[i] = 32'b0;
         1:  bus[i] = req_rdata;
         2:  bus[i] = iret_addr_in;
         3:  bus[i] = isr_entry;
         4:  bus[i] = pc_pointing;
         5:  bus[i] = 4;
         6:  bus[i] = id_simm32;
         7:  bus[i] = id_uimm32;
         8:  bus[i] = rf_rd1;
         9:  bus[i] = rf_rd2;
         10: bus[i] = alu_res;
	 11: bus[i] = data_temp[0];
	 12: bus[i] = data_temp[1];
	 13: bus[i] = past_pc;
	 // 14/15 是 CSR 机制专用的两项（见上面「CSR 文件」那一节）。
	 //   ⚠ 14/15 是 bus_sel 仅剩的两个空位，用掉就没有了 —— 所以
	 //     "多一个内部寄存器"以后只能走这条通用的 CSR 读口，不能再开新源。
	 14: bus[i] = csr_rdata;
	 15: bus[i] = simm12;
       endcase 

assign abus = bus[0];
assign bbus = bus[1];

   //========================================================================
   // 调试状态口（组合）。索引表见 doc §3.4 —— **精确译码**：
   //   0x00-0x0F 走 regf 的专用读口，0x10-0x1F 走这个 case，
   //   0x20 及以上 DM 自己判 BAD_ADDR（这里不需要关心）。
   // 停机期间这些值静止，所以"逐个慢慢读"不会互相不一致，不需要快照寄存器组。
   // ⚠ 唯一例外是 0x16 的 ALU flag：它们是纯组合的活信号，单独存了快照
   //   （见上面 alu_flags 那一节）。
   //
   // 0x12 / 0x17 的 mpc 派生字段打一拍（2026-10-09）
   // -------------------------------------------------------------------------
   //   `mc_mpc` 是**negedge** 寄存器（微码控制字必须在 posedge 工作沿上稳定，
   //   见 mcode_ctrl_v2.v），而调试模块（DM）整个跑在 posedge 上。mc_mpc 直接
   //   进这个组合 mux 就形成一条 **negedge → posedge** 路径 —— 它只有半个周期
   //   预算。实测这就是 nextpnr 报的那条临界路径，而且比它更长的一条是
   //         mc.mpc(neg) -> interrupt_pending -> dbg_val mux -> dbg_state
   //                     -> byte_sel -> dm.s_cur / dm.tx_data
   //   14 级，等效 28 级整周期，把跨沿那条锥顶到了榜首。
   //
   //   这两条都**只服务调试读回**，所以在这里各打一拍、只喂给 dbg_val 的 mux：
   //     1) 停机时 mpc 被 ce 冻住，寄存副本与组合值**逐位相同** —— 零语义变化；
   //     2) 运行中（PC 采样，doc §3.4）只晚一拍，采样本来就是统计性的。
   //   ⚠ 真正的 `interrupt_pending`（喂微码控制器做中断检测）**一个字都不动**，
   //     这里只是给它存了一份**只给调试口读**的副本。
   //   打完这一拍后，这个 mux 里不再有任何 negedge 来源，整条读回锥变成
   //   posedge → posedge；剩下的跨沿路径只有
   //     mc.mpc -> pc_bnd -> bp_* -> dm.stop_reason（8 级，等效 16），
   //   已经低于最长的同沿路径（21 级），不再是约束。
   //========================================================================
   reg [11:0] dbg_mpc_r;
   reg        dbg_intr_pending_r;
   // 0x1E（总线状态口）同样打一拍：它组合自 req_valid / req_done / req_ready，
   //   直接进 dbg_val 会形成"总线协议 → DM 状态机"的长锥（2026-11-09 那版
   //   把 dm.tx_data/s_cur/rm 等一串终点顶进深度排行前 10）。
   //   停机时 CPU 冻结，寄存副本与组合值逐位相同 —— 零语义变化。
   reg [7:0]  dbg_bus_r;
   always@(posedge clk)
     if(rst) begin
        dbg_mpc_r          <= 12'h0;
        dbg_intr_pending_r <= 1'b0;
        dbg_bus_r          <= 8'h0;
     end else begin
        dbg_mpc_r          <= mc_mpc;
        dbg_intr_pending_r <= interrupt_pending;
        dbg_bus_r          <= {req_valid, req_we, mctrl_req_byte_en, req_done, req_ready};
     end

   always@(*) begin
      // 0x20-0x2F = CSR 窗口。用**调试侧**那一份译码（csr_rdata_dbg）。
      //   ⚠ 不要改成 csr_rdata —— 那根线由 data_temp[0] 选号，调试器读不到东西；
      //     而如果反过来让 csr_sel 去选 dbg_idx，就会把 dm.pst 组合地带进 CPU
      //     数据通路、长出那条 26 级的 DM→CPU→DM 环（见上面 csr_decode）。
      if (dbg_csr_re) dbg_val = csr_rdata_dbg;
      else
      case (dbg_idx)
	8'h10:   dbg_val = pc_pointing;                       // PC（下一条取指地址）
	8'h11:   dbg_val = past_pc;                           // CUR_PC（当前指令地址）
	8'h12:   dbg_val = {20'h0, dbg_mpc_r};          // mpc 的 posedge 副本，见上
	8'h13:   dbg_val = {24'h0, mc_opcode};
	8'h14:   dbg_val = mc_ctrl_signal;                    // 当前微指令控制字
	8'h15:   dbg_val = ir_instruct_out;                   // 当前指令字
	8'h16:   dbg_val = {26'h0, alu_flags};                // 快照，见上面 alu_flags
	8'h17:   dbg_val = {29'h0, is_ifetch, isr_running, dbg_intr_pending_r};
	8'h18:   dbg_val = iret_addr_in;                      // 真身在 intr_ctrl 的 MMIO 0x3E0
	8'h19:   dbg_val = data_temp[0];
	8'h1A:   dbg_val = data_temp[1];
	8'h1B:   dbg_val = alu_res;
	8'h1C:   dbg_val = req_addr;
	8'h1D:   dbg_val = req_wdata;
	8'h1E:   dbg_val = {24'h0, dbg_bus_r};   // 打一拍的副本，见上面 dbg_bus_r
	8'h1F:   dbg_val = isr_entry;
	default: dbg_val = rf_regV;                           // 0x00-0x0F = r0..r15
      endcase
   end

endmodule
