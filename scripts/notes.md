# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `scripts/exp_single_edge_pnr.sh`

### 原第 2–7 行

> 核内单沿化实验 —— 综合/布线命令
> 分支：exp/mcode-single-edge
> 目的：看跨沿路径是否消失、fmax 是否提升（预估：半周期预算 -> 整周期）
> ⚠ 跑之前先确认在实验分支上；master 未被改动。

### 原第 37–41 行

> 6) 与基线对照（master，方法完全相同）
> cd $REPO && git switch master && cd tops/dbg && \
> make pnr build_save=1 2>&1 | tee /tmp/pnr_master.log
> 基线已知：cpu_clk fmax = 28.60 MHz，关键路径 17.48 ns，posedge -> negedge
> 对比项：fmax / 关键路径边沿 / 总延迟 / 资源

### 原第 43–72 行

> 实验结果（2026-10-02 实测；同一套 tops/dbg、同一个 cpu_clk 约束）
> 方案                          关键路径边沿        fmax       关键路径延迟
> master 基线                   posedge -> negedge  28.60 MHz  17.48 ns（半周期预算）
> 核单沿化（intr_ctrl 之前）     negedge -> posedge  26.23 MHz  19.06 ns（半周期预算）
> 核 + intr_ctrl 单沿化（本分支）posedge -> posedge  40.55 MHz  24.66 ns（整周期预算）
>
> ★ 判据达成：卡住 fmax 的 cross-edge 路径消失了。前两轮的关键路径都是
> "negedge 触发器 -> posedge 触发器"，只能按半个周期结算（17.48 / 19.06 ns
> 分别是 28.60 / 26.23 MHz 的一半周期）；现在这条换成了一条 24.66 ns 的
> **整周期**路径，于是 28.60 -> 40.55 MHz（+42%）。
>
> ★ 证据：11:55 那轮的网表里还有 soc.ic.irqs_DFFNRE / isr_global_en_DFFNRE /
> req_rdata_DFFNRE（negedge），12:21 这轮 soc.ic 里 **一个 DFFN 都没有**、
> 只剩 isr_addr[*]_DFFE（posedge）—— 说明这份 log 确实对应 907c475 的改动。
>
> 新关键路径 24.66 ns = 11.03 ns logic + 13.63 ns routing；
> 起点 soc.dm.rm_DFFR_Q.Q（调试模块的 rm，不是 cpu_clk 域的核内逻辑），
> 终点 soc.cu.pc.data_DFFRE_Q_14.CE —— 还是 PC 那串深层 CE 链
> （root cause 是 yosys opt_dff 把条件写折叠进 CE，见 regf/pcptr 的历史讨论）。
> 下一步想再提 fmax，就该对这条 CE 链下手，而不是再找跨沿路径。
>
> 资源基本持平（与 26.23 那一轮比）：LUT4 11838->11979，MUX2_LUT5 3101->3126，
> DFF 2469->2471，BSRAM 26，RAM16SDP4 24，IOB 10。intr_ctrl 单沿化本身
> 只多出 ~140 个 LUT4。
>
> 上板：人已实测，现象正确。
> 本轮 log 留在 /tmp/pnr_single_edge_v3.log（上一轮 /tmp/pnr_single_edge.log）。

## `scripts/exp_uart_muldiv_build.sh`

### 原第 2–76 行

> 带「片上串口 uart1 + 硬件乘除法」的整板比特流 —— 生成命令
>
> 产物：tops/dbg/build/pico_dbg.fs
> 分支：master（当前已含单沿化，fmax 基线见 exp_single_edge_pnr.sh）
>
> ⚠ 本脚本由**人**自己跑（AGENTS.md §1）；agent 不代跑 yosys/nextpnr/pack。
>
> 一、改了哪两个开关
> 默认 tops/dbg 构建： extra_flags = -D DBG            （另有默认 -D RAM_INIT）
> 本脚本：             extra_flags = -D DBG -D USE_USART -D USE_MULDIV
>
> 1) -D USE_USART  打开片上第二个串口 uart1
> * 它挂在北桥的**设备 6**，MMIO 基址 0xFFFF_F400，own[6] 可以交给 DMA。
> * 引脚 dbg.cst 里已经有了：uart1_rx = pin 74，uart1_tx = pin 73。
> * uart_dev.v 常驻 rtl_srcs（Makefile:40 的说明），**不需要改源文件清单**。
> * 寄存器（devices/std-uart/uart_dev.v，32 位布局）：
> +0x00 DATA  写=入 TX FIFO（要求 tx_ready）  读=从 RX FIFO 取一个
> +0x04 DIV   位周期 = DIV+1 个 clk。**必须写字**
> 13.5MHz -> 116，27MHz -> 233
> +0x08 STAT  bit0 tx_ready(TX FIFO 未满) / bit1 rx_req / bit2 tx_busy
> bit3 rx_full / bit4 rx_empty
>
> ⚠ 别和调试串口搞混：dbg_rx/dbg_tx（pin 70/69，115200，dbg_reload=233）
> 是 -D DBG 的 DM 自带的，**一直都在**，跟 USE_USART 无关。
> "能打印的串口"你其实已经有了；USE_USART 多给的是给应用程序用的口。
>
> 2) -D USE_MULDIV  打开 alu.v:63 里的硬件乘除单元（divider_32 / multiplier_32）
> * 默认是裁掉的，所以**默认板上程序里一条乘除都不能有**
> （见 tops/dbg/prog/led_flow_c.c 的警告）。
> * 打开后：mulu/divu/remu/remiu 走硬件快路径（仿真实测 11 拍），
> muliu/diviu 满程 45 拍（run.sh 的 IPC 表）。
> * mul32.v / div32.v 本来就在 rtl_srcs 里，同样不用改清单。
>
> ⚠ 顺带查出来的**既有**缺陷（不是本次改动引入）：mul32 的移位加里
> `{prod_hi + multiplicand, prod_lo}` 是 **32 位加法**，高半部分的进位
> 被丢掉，所以 **product_high（= OP_MULH）对大数是错的**（低位永远是对的）。
> 已用黄金模型逐位复现，旧版/新版一模一样。目前**打不到**：汇编器
> （tools/assembler/src/instruct_def.c）只有 muliu/mulu，**没有 mulh
> 助记符**，所以 OP_MULH 没有入口；但将来谁把 64 位乘法接上就会踩到。
> 修法很小（product 加宽 1 位让进位有地方放），但要单独提交。
>
> 二、⚠ 时序预警（这次的重点，跑完必须先看这个）
> 背景（已实测）：mul32.v / div32.v 原来是**两相流水** ——
> posedge 算加法/减法存进流水寄存器，negedge 再收进 product/rem_quot_temp。
> 上一轮把 CPU 核和 intr_ctrl 单沿化，整板 fmax 才从 28.60 提到 40.55 MHz；
> 一开 USE_MULDIV，这两个 negedge 触发器就活了，cross-edge 路径重新出现：
> cpu_clk fmax 40.55 -> 27.28 MHz，关键路径回到 posedge -> negedge，
> 终点 soc.cu.au.mtpl_unit.product_high_DFFNRE_Q_26.CE，
> 18.33 ns = 7.18 logic + 11.15 routing（半周期预算）。
> 板上 27MHz 只剩 1% 余量 —— 这次综合要看的正是**它有没有被修掉**。
>
> 修法（已落地，见 rtl-design/mul32.v / div32.v 的文件头）：把两相合成
> **一个 posedge 块**，流水寄存器退化成纯组合中间量（省掉 64+128 个 DFF），
> 模块里不再有 negedge。期望：关键路径的边沿关系回到 posedge -> posedge，
> fmax 回到 40 MHz 量级（具体以 PnR 为准，还要和 UART/乘除新增的逻辑一起看）。
>
> 如果 fmax 仍然低于 27 MHz：这块板子的 27MHz 晶振是**直连**的（没有 PLL），
> 时序分析不收敛就等于上板不稳 —— 把 log 贴回来接着查，别蒙混上板。
>
> 三、⚠ make 不会因为 user_flags 变了而重编
> synth_file 的依赖里只有源文件和程序，**没有 extra_flags**。
> 所以不删旧产物的话，`make bit` 会直接说 "up to date"，
> 你还以为重编了、其实拿到的是上一版比特流。脚本里已经带上 rm。
>
> 四、上板之后：程序不用重新综合
> 比特流和程序是分开的：烧上这个比特流后，用 DM 下载程序即可，不用重综合。
> python3 tops/dbg/dbg_host.py --prog <prog> --secs 20 --restore
> 现成的串口测试程序：legacy/usart/hello_usart.c
> ⚠ 它里面是 `#define UART_DIV_SIM 0`（仿真用），真机 27MHz 要改成 **233**。

### 原第 109–118 行

> 4) 上板
> 先只下到 SRAM 试（掉电即失，最安全）：
> cd $BDIR && make just_run build_save=1 user_flags="$FLAGS"
> 确认没问题再烧 flash（掉电保留）：
> cd $BDIR && make flash    build_save=1 user_flags="$FLAGS"
>
> 5) 对照
> 不带这两个开关的基线（单沿化后）：cpu_clk fmax = 40.55 MHz，
> 关键路径 posedge -> posedge，24.66 ns。完整记录：
> exp_single_edge_pnr.sh 的「实验结果」段 / /tmp/pnr_single_edge_v3.log

## `scripts/rtl_path_depth.py`

### 原第 2–101 行

> rtl_path_depth.py —— **不综合**地找出 RTL 里最长的组合路径
>
> 用法（一条命令；本脚本自己完成全部展开，可在仓库任意目录执行）
> python3 scripts/rtl_path_depth.py                     # = make full 的配置，top10
> python3 scripts/rtl_path_depth.py --topN 10 --brief   # 一行一条，只想要长度
> python3 scripts/rtl_path_depth.py --topN 20 --full    # 带完整算子链
> python3 scripts/rtl_path_depth.py --build full bus_pipe_flag=
> # 换配置：源清单照样自动取
> python3 scripts/rtl_path_depth.py --from 'dm\.con_ready' --to 'dm\.(s_cur|tx_data)'
> # 量"某个源头自己的锥有多深"
> python3 scripts/rtl_path_depth.py --tree 已有.tree.json  # 复用现成展开结果
>
> 省略 --tree 时本脚本自己完成展开：
> 1) 在 tops/dbg 下跑 `make -n <目标...>`（**dry-run，不综合**），从 yosys 那一行
> 取 -D 开关、-I 目录、源文件清单和顶层模块名；
> 2) 让 Verilator 展开成 AST（只做 parse/elaborate/inline/优化，**不综合、不映射
> 工艺、不做时序分析**）；
> 3) 挑 `*_deadAllScoped.tree.json` 里编号最小的那棵 —— 内联+死代码消除之后、
> **调度之前**的扁平网表，本脚本的标定就基于它。
>
> --from / --to 都是正则：--from 只让匹配的寄存器当路径起点，--to 只保留匹配的终点。
> **--from 是量"新功能有没有埋长路"的关键**：排行对每个终点只留最长的一条，某个源头
> 自己的锥只要被同终点的旧长路盖住就永远排不上来，必须单独点名。
>
> ⚠ 本脚本给 Verilator 加 `-Wno-ASSIGNIN`：alu.v 的 clk/rst 曾经写成 `inout`，
> Verilator 会当成"给输入口赋值"直接 %Error 中止（2026-10-20 已由人改成 input）。
> 保留这个开关当兜底：SoC 里还有 gpio/SDRAM 等 inout 端口，别让端口方向的 wart
> 再把展开整个卡死 —— 分析只看组合路径，跟 inout 的驱动方向无关。
>
> 它给出什么 / 不给出什么
> 给出：按估算"LUT 级数"排序的最长**寄存器到寄存器**组合路径，以及每条路径
> 的完整算子链（每个算子带 RTL 文件:行）。
> 不给：ns / fmax。那是综合与布线的事，本脚本不碰（见 AGENTS.md 第 1 条）。
>
> 代价模型是**估算**，绝对值偏保守（字级建模、不做位展开、存储器读按 mux 树
> 估），请当成"排序依据"，不要当 ns 用。真正可信的是路径的**走向**。
>
> 几个已经踩过、又在这里修掉的坑（改之前先看这里）
> 1) `always @(posedge clk) if (ce) alu_res = alu_res_comb;` —— 时钟块里的
> **阻塞**赋值仍然是寄存器。当成组合会把 alu_res -> 地址 -> 设备回读 ->
> 总线 -> ALU 连成一个不存在的环。（cpu_2bus_ver.v:325）
> 2) if/else-if 链、三目链、case 的分支是**互斥**的，综合出来是一级并行 mux，
> 不是 N 级级联。逐层 +1 会把 ALU 那个 16 路 case 算成 8 级。
> 3) mux 的 select 和 data 是**并行**的（取 max），不是串行（相加）。
> 4) 同一个条件语句在 Verilator lowering 后可能被嵌套复制好几份，
> 按 RTL 位置去重，否则 mux 级数重复计入。
> 5) `sel = 0; sel[X] = 1` 这种**部分位写入**读到自己时不算依赖（各 bit 独立），
> 否则会造出假自环 + 假的长链。
>
> 2026-10-09 校准：两个系统性偏差（改动都在这两个方向上）
> 起因：这个脚本把 nextpnr 报的**真瓶颈排到了 #23**，据此做的优化决策全错。
> 对完 nextpnr 的输出，偏差正好是两个：
>
> A) **不区分时钟沿** —— 原来只判断"是不是时钟块"，把 POS/NEG 扔了。
> FPGA 里跨沿路径只有**半个周期**预算：
> 同沿 pos->pos / neg->neg : T
> 跨沿 pos->neg / neg->pos : T/2   → 等效 2 倍延迟
> 漏掉它，所有跨沿路径被系统性低估一半。
> 实测：nextpnr 的真临界路径是
> soc.cu.mc.mpc(neg) -> soc.dm.rm_cnt/rm_code -> soc.dm.stop_reason(pos)
> 8.08 ns，1/(2×8.08ns) = 61.85 MHz，与 nextpnr 输出逐位吻合。
> 现在每条路径都标出 [起点沿▸终点沿]，并按 ×2 折算成"等效整周期深度"。
> `--no-edge` 可关掉，用于 A/B 对照。
>
> ⚠ 罚必须**在路径搜索里面**生效，不能"先求全局最长路、再看它的起点属于
> 哪个沿"：跨沿的**短**路径完全可能比同沿的长路径更紧。所以每个终点分
> 两桶各自独立求最长（同沿桶 / 跨沿桶），再取
> eff = max( d_同沿 , 2 × d_跨沿 )
> 用 Analyzer._src_blocked 把不属于本桶的起点屏蔽掉。
>
> B) **把可结合/交换的线性链按每节点一级算** —— 综合器对 &/|/^ 建的是
> **平衡树**（N 个叶子 → ceil(log2 N) 级），与 AST 怎么嵌套无关。
> Verilator 的 Dfg 会把 `case` 的互斥分支合并成一串线性 OR，于是 14 路
> 操作数总线 mux 被算成 8 级以上，长期霸占榜首。见 assoc_leaves()。
>
> 两个偏差的量化效果（同一棵树，-DDBG -DBUS_PIPE -DUSE_MULDIV -DUSE_USART）：
> 终点                校准前   校准后
> cu_iret_addr         24       21（同沿）
> slice0/1.state       23       19（同沿）
> bctl.p_mem           12       11（同沿，第 16 位）
> dm.s_cur / tx_data   23       14 → 跨沿，等效 28 → **#1/#2**
> dm.stop_reason       11（#23） 8  → 跨沿，等效 16 → #10
>
> 顺带修掉的三个真 bug（都会让"起点"认不出来，进而让 A) 失效）：
> * explain_var/explain_arr 原来先塞一个"变量自己当源"的默认值，再靠
> `b > best[0]` 去顶 —— 被屏蔽的驱动深度很负，永远顶不掉那个 0，
> 于是变量把自己报成源，屏蔽形同虚设。改成从 None 起、只由驱动决定。
> * ARRAYSEL 主干用的是 `if b > base`，路径**直接从一个寄存器出发**时
> b == base == 0，带源名字的那条链会被丢掉。
> * explain 的 memo 原来只按节点 id 做键，而 src_allow 是逐终点变的，
> 结果会跨终点泄漏。现在键里带上 src_allow。
>
> 与综合结果的交叉验证：tops/dbg/build/pnr_uart_muldiv.log 里有一条 nextpnr 的
> 真临界路径（soc.cu.alu_res -> ram_win_adapter -> dma -> rf.regs mux -> ALU ->
> 乘法 product_low），本脚本对当前默认构建给出的头名同样穿过
> CPU 总线 mux → ALU → 调试状态口 → DM，方向一致。

### 原第 546–553 行

> 时序 vs 组合 —— 这里有个坑：
> `always @(posedge clk) if (ce) alu_res = alu_res_comb;` 用的是**阻塞**
> 赋值，但 alu_res 仍然是寄存器（cpu_2bus_ver.v:325）。若把它当组合，
> 整条 alu_res -> 地址 -> 设备回读 -> 总线 -> ALU 的链会连成一个假环。
> 所以：**时钟块里的赋值一律算寄存器**，只有函数/任务内联出来的
> __Vfunc_/__Vtask_ 临时量例外（它们是喂给触发器的纯组合逻辑）。
> ⚠ 守卫条件对**时序**赋值同样重要，必须一起算出来（见下面 sequential 分支）。
> 原来是只在组合分支里算的，等于把时钟块的 if/case 条件整个丢掉。

### 原第 560–573 行

> ⚠⚠ 守卫条件必须跟着终点一起记（2026-10-09，第三次校准）
> `always @(posedge clk) if (c) q <= d;` 综合出来不是"d 进 q"，
> 而是 **q 带一个 CE 脚 = c**。所以进 q 的时序路径是
> max( d 的路径 , c 的路径 )
> —— 这正是 yosys 的 opt_dff 系列会做的事。
>
> 原来这里只记 rhs、把 ctx 丢了，于是"D 很短但 enable 很长"的
> 寄存器深度被算成 ≈0。nextpnr 前后报过的**三条**真临界路径
> 全都栽在这上面：
> soc.cu.pc.data.CE        （分支条件折进 PC 使能）
> soc.dm.stop_reason       （dbg_mpc != mpc_prev 等条件）
> soc.cu.au.div_unit.quotient.CE（除法器的收商条件）
> 修复后它们才会第一次出现在排行里。

### 原第 699–703 行

> 排序键：**先要有起点，再看深度，最后看链路长度**。
> * 没有起点的候选是"纯常量喂出来的逻辑"，它压根不是一条时序路径
> （没有发射寄存器就没有 setup 关系），必须先淘汰 —— 否则它会把
> 被 _src_blocked 屏蔽掉的源"顶掉"，让分桶失效；
> * 深度相同时取链路更长的，保住源名字（launch_reg 靠它认时钟沿）。

### 原第 845–848 行

> ⚠ 起点**不能**先塞一个"变量自己当源"再靠 `b > best[0]` 去顶它：
> 被 _src_blocked 屏蔽掉的驱动深度是 _BLOCKED（很负），永远顶不掉
> 那个 0 —— 于是变量会把自己报成源，屏蔽形同虚设，跨沿分桶失效。
> 必须从 None 起，只由驱动决定；驱动链都没留下名字时才用变量名兜底。

### 原第 876–879 行

> ⚠ 起点**不能**先塞一个"变量自己当源"再靠 `b > best[0]` 去顶它：
> 被 _src_blocked 屏蔽掉的驱动深度是 _BLOCKED（很负），永远顶不掉
> 那个 0 —— 于是变量会把自己报成源，屏蔽形同虚设，跨沿分桶失效。
> 必须从 None 起，只由驱动决定；驱动链都没留下名字时才用变量名兜底。

### 原第 957–961 行

> ⚠ "有没有起点"必须在**选桶的时候**判，不能等选完再判：
> 源全被屏蔽时，纯常量喂出来的逻辑照样能把各级算子累加出一个很大的
> 深度（实测跨沿桶能给出 21 而链里一个 src 都没有）。先按 `2*d2 > d1`
> 选桶、再查 src，就会把这个假深度选中、然后清零，把同沿桶那条**真的**
> 21 级路径一起丢掉。

