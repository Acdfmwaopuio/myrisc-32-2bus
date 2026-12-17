# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/sdram/board_cpu_test.c`

### 原第 1–30 行

> devices/sdram/board_cpu_test.c —— CPU 侧（lw/sw/lb/sb + 非对齐）SDRAM 自检【C 版】
>
> 跑法（主机下载、跑完读结果块判定）：
> python3 devices/sdram/board_cpu_test.py --prog c
>
> 为什么要有这一支
> DM 的 LB/SB 是**直接往总线上注事务**（板级设备测试 board_dm_test.py），它证明
> "设备好"，但没走 CPU 的 LOAD/STORE 微码（req_byte_en 怎么产生、读回数据怎么
> 掩码、非对齐地址怎么进窗口层）。这份走的就是 CPU 那条路。
>
> 结果块（写在 RAM 0x7F00 起；DM 用 LB 读回。0x7F00 在 data4，程序镜像只占
> 0x0 起 1.5KB 左右，栈在 0x4000 往下，互不干扰）：
>
> +0x00 标记        0x5A5A0001 已开始 / 0xA5A50000 已跑完（哨兵 0xDEADDEAD = 没跑起来）
> +0x04 失败条数
> +0x08 首错编号    +0x0C 首错读回    +0x10 首错期望
> +0x14 自动刷新次数   +0x18 期间拍数（两者之比应 ≈ REF_PERIOD 384）
> +0x1C 1KB 写循环拍数 +0x20 1KB 读循环拍数
> +0x24 跑完那一刻的 SDRAM STATUS
>
> ⚠ 不出现 `*` `/` `%`（不依赖比特流里的乘除单元；数组下标的 *4 是移位）。
> 主机在下载前会检查生成的汇编里有没有 mul/div/rem。
>
> 实测（2026-10-17，Tang Nano 20K，带 SDRAM 的 dbg 比特流）：
> 标记 0xA5A50000、失败 0 条；刷新 700 次 / 270026 拍 = 385.8 拍一次（配置 384，
> 偏差 0.5%）；CPU 侧吞吐 写 151 拍/字、读 178 拍/字 —— 27MHz 下约
> 0.70 / 0.59 MB/s，而设备上限是 11.27 MB/s（差的是 8 拍取指与桥周转）。

## `devices/sdram/hsb_sdram.v`

### 原第 1–56 行

> hsb_sdram.v —— sdram_32b 的握手总线（从机）**数据口**适配器
>
> 位置
> CPU/DMA → bus_reg_slice → north_bridge → [本模块] → sdram_32b → 颗粒
> 本模块只做一件事：把"电平式三相信手"翻译成 sdram_32b 要的"单拍 rd/wr
> 脉冲 + 等 busy/data_ready"，并把读数据锁存到 done 电平期间。
>
> 地址语义（重要，接 SoC 前必须看清）
> * req_addr 取 **[22:0]** 当字节地址 —— 即"设备不吃基址，直接拿低 23 位"。
> 这是本仓库 RAM 窗口适配器同一套约定（见 soc_v2.v 关于 ram_win_adapter
> 那段注释）：只要求窗口**按自己的大小对齐**。8MB 窗口只要起点 8MB 对齐
> （例：0x0080_0000）就成立，北桥不必减基址。
> req_addr[31:23] 被忽略 —— 换句话说，本设备**假定北桥已经做完窗口译码**。
> * addr[1:0] 被 sdram_32b 忽略（字对齐）。本模块是"**对齐字 + 字节使能**"
> 语义：一次事务 = 一个对齐 32 位字。**不是** ram_win_adapter 那种
> "以 req_addr 为起点的 4 字节窗口"语义。
> ⚠ 这个差别会咬人：cpu_2bus_ver.v:118-121 把读回数据按 req_byte_en 做
> **掩码**、并按"窗口已经对齐到 req_addr"来用；ram_win_adapter 内部做了
> 那个移位。所以要把 SDRAM 直接铺成 CPU 的线性窗口，中间还得有一层
> 窗口/非对齐适配器（见本目录 README「接进 SoC 还差什么」）。
> 本模块服务的是"对齐字"的用法：DMA 大块搬运、或 MMIO 寄存器窗口。
>
> 为什么 rd/wr 必须是**组合**脉冲（本文件最容易写错的地方，也是负例 1）
> sdram_32b 的契约：**只有 accepting=1 的那一拍才能发 rd/wr**。刷新到期时
> accepting 会拉低（控制器优先去发刷新），此时发进去的命令被**静默丢弃**
> （参考工程实测丢过 335 次写）。
>
> 如果按常规写法把命令"寄存一拍"再发出去：
> 第 N 拍主机抬 valid、从机看到 ready → 第 N+1 拍才把 rd 打出去，
> 而第 N+1 拍 accepting 可能已经因为刷新到期变低 —— 命令丢了，而适配器
> 还在傻等 data_ready/busy，**死等**。
> 所以这里 rd/wr 是 `req_valid && req_ready` 的组合函数：命令**就在 ready
> 成立的那一拍**发出去，而 ready 本身带 accepting，两者天然同拍。
>
> 顺带解决"一条命令发两拍"的问题：一旦进入 st_wait，status 就不是 st_ready，
> 于是 req_ready=0、rd/wr 自动落回 0，命令天然只有一个脉冲。
>
> 为什么 req_ready 要带 accepting（负例 1 的另一半）
> req_ready 必须是**组合**的（协议文档「陷阱」一节：ready 打拍会让主机拿到
> 过期 ready，把上一笔的 done 当本笔）。这里 ready = 空闲 && 控制器可接单。
> 于是：
> * 初始化那 200us 里 ready=0，CPU 访问 SDRAM 会**停住**（总线没有超时
> 通路，这是协议规定的行为，不是 bug）——接 SoC 时要知道这一条。
> * 刷新的 5 拍窗口里 ready=0，主机等着，命令**不丢**、刷新也**不饿死**。
>
> 完成判据
> 读：data_ready 那一拍锁存 dout（= sdram_32b 的 dout，组合自 DQ）。
> 写：sdram_32b 没有"写完成"脉冲，按它的契约靠 **busy 起来再落下**判断。
> 所以一次写比读多 1 拍（要看到 busy 落下的那个沿）。

## `devices/sdram/hsb_sdram_cfg.v`

### 原第 1–37 行

> hsb_sdram_cfg.v —— sdram_32b **配置/状态寄存器口**的握手总线从机适配器
>
> 为什么单独一个端口，而不是塞进数据口的高位地址
> * 数据口的地址是 23 位字节地址、整个窗口都要用；拿高位去编码寄存器等于
> 把窗口切碎，还要在数据口里做"这是寄存器还是内存"的分支。
> * 本仓库已有先例：DMA 与 bus_ctrl_reg 就是同一片地址区里的两个端口
> （north_bridge 的 d8 / d9）。两个端口 = 两个 MMIO 槽，译码交给北桥，
> 设备内部干净。
>
> 寄存器映射（偏移 = req_addr[4:2]，8 个槽只用 0..3）
> +0x00 REF_PERIOD  RW   自动刷新周期（clk 拍），0 = 关掉自动刷新
> +0x04 REF_FORCE   W1P  写 bit0=1 强制插一次刷新；读回恒 0
> +0x08 STATUS      RO   [0]busy [1]init_done [2]refresh_pending
> [3]force_refresh [4]refresh_active [7:5]state
> +0x0C REF_DONE    RO   累计自动刷新次数（32 位回绕）
> +0x10..+0x1C      未实现：**读 0、写忽略**
>
> ⚠ 未实现槽必须**严格译码**：只接 cfg_addr[1:0] 的话 0x10 会别名到 0x00，
> "写 0x10 把刷新周期改掉"这种鬼故事就是松译码来的（devices/gpio_reg.v
> 的注释里记着同一个教训）。
>
> 时序（sdram_32b 的 cfg 读是**寄存输出、有 1 拍延迟**）
> 写：请求那一拍把 cfg_we/cfg_addr/cfg_wdata 摆出去（组合），控制器在这个沿
> 写进去 —— 所以写是 **1 拍** 完成。
> 读：请求那一拍把 cfg_addr 摆出去，控制器在这个沿把 cfg_rdata 更新成对应值
> （下一拍有效）。适配器下一拍把它锁进 req_rdata，再下一拍给 done ——
> 所以读是 **2 拍** 完成。
> 两条都不违反"req_done=1 期间 req_rdata 稳定"。
>
> `req_rdata` 用**寄存器**给出（不是把 cfg_rdata 直连出去）：sdram_32b 那边
> 特意把 cfg 读做成寄存输出就是为了不在"地址→译码→读数据→总线"上留一条跨
> 模块组合路径，本模块再直连出去就等于把它接回来了。

## `devices/sdram/hsb_sdram_win.v`

### 原第 1–43 行

> hsb_sdram_win.v —— 窗口层：把 hsb_sdram（字级）变成"字节窗口语义"的从机口
>
> 为什么必须有这一层
> CPU 侧（cpu_2bus_ver.v:118-121）**只按 req_byte_en 做掩码**：
> req_rdata[7:0]   = req_byte_en[0] ? req_rdata_in[7:0]  : 0
> ...（4 个字节各自掩码）
> 它**不做移位**。也就是说：一次 `lb 0x...01` 拿到的是哪个字节，完全取决于
> 设备返回的 req_rdata 是不是"以 req_addr 为起点的 4 字节窗口"。
> 本仓库的 ram_win_adapter.v 文件头第 6~12 行把这件事写明了，并且移位是
> **设备侧**做的。所以字级端口（对齐字 + 字节使能）直接铺成 CPU 线性窗口，
> `lb`/非对齐访问就会**静默读错字节**。
>
> 本层做的就是 ram_win_adapter 那套映射，只是下游从"宽 RAM"换成"字级 SDRAM"：
>
> 读（off = req_addr[1:0]；idx = req_addr[22:2]；A = 字 idx，B = 字 idx+1）
> off == 0 : window = A
> off != 0 : window = (A >> 8*off) | (B << (32-8*off))
> -> 要读**两个**字（第二次访问）
> 写（把 req_wdata / req_byte_en 拆到两个字）
> strb_A  = req_byte_en << off          wdata_A = req_wdata << 8*off
> strb_B  = req_byte_en >> (4-off)      wdata_B = req_wdata >> (32-8*off)
> -> strb_B == 0 时只写一个字（偏移处写 1~3 个字节不用碰第二个字）
>
> 于是对外契约跟 ram_win_adapter **逐字一致**：
> * 读：返回从 req_addr 起的 4 个字节，小端装进 req_rdata[7:0..31:24]
> * 写：req_byte_en[k]=1 时把 req_wdata[8k+7:8k] 写到字节地址 req_addr+k
> * req_addr[1:0] 只是字节指针，非对齐访问天然可用
> * 窗口顶端越界**自然回卷**（idx+1 在 21 位字地址里绕回 0）
> ⚠ 回卷是 ram_win_adapter 的既有行为，照抄；要改成"不许越界"得另说
>
> 时序代价（实测见 README）
> 字级一次访问 6 拍读 / 7 拍写；套上本层后**对齐访问 +1 拍**（多一级流水寄存器），
> 非对齐访问要 2 笔字事务 ≈ 15/17 拍。要省那 1 拍只能把 done 组合透传出去 ——
> 那会在"从机 → 主机"的返回路上加一条跨模块组合路径（本仓库 fmax 的痛点，
> 见 agent/握手总线协议.md 的陷阱一节），**不做**。
>
> 下游握手：本模块是 hsb_sdram 的**主机**
> 顺序严格按协议：等 w_ready → 抬 w_valid → 等 w_done（收数）→ 撤 w_valid → 等 w_ready
> （S_IDLE 里顺便看一眼 w_ready，闲着就同拍发出去 —— 抄 bus_reg_slice.v 的旁路，省一拍）

### 原第 132–136 行

> 上游看到的
> req_ready 组合、且**与 req_valid 无关**（协议陷阱：ready 打拍会让主机
> 拿到过期 ready，把上一笔的 done 当本笔）

### 原第 181–184 行

> 第一笔字事务完成

## `devices/sdram/run.sh`

### 原第 2–31 行

> run.sh —— SDRAM 独立设备（握手总线从机，含窗口层）仿真回归
>
> bash run.sh          正例（期望 PASS）
> bash run.sh neg      6 个负例（期望全部 FAIL —— 证明测试不是空跑）
> bash run.sh all      两者都跑，并自检"期望结果是否真的出现"
>
> 为什么要有负例
> "PASS" 本身不能证明测试有效：一个永远不报错的 tb 也会 PASS。所以这里故意注入
> 6 种典型错误，看测试会不会红：
>
> 字级层（hsb_sdram.v）
> nc1  req_ready 去掉 accepting 门控 -> 控制器还没配置好/正在刷新时也报 ready，
> 命令发进去被静默丢弃 -> 挂死（参考工程实测丢过 335 次写的那个坑）
> nc2  字节使能取反                    -> 字节使能测试必须红
> nc3  地址右移一位（漏接 addr[0]）    -> **颗粒阵列对拍**必须红
> （只做 write-then-read 抓不到地址错：读写走同一个错地址永远自洽）
> nc4  req_done 恒 1（与事务脱钩）     -> 主机立刻"完成"，收到垃圾
>
> 窗口层（hsb_sdram_win.v）
> nc5  读窗口的移位方向弄反            -> 非对齐读必须红
> nc6  写不拆到第二个字（strb_B 恒 0） -> 跨字非对齐写必须红
>
> 注入用 python 做**精确串替换**并断言替换成功 —— 不用 sed：
> `req_addr[ADDR_W-1:0]` 这种串在 sed 的基本正则里会被当成字符类，静默不匹配。
> 只改被注入的那个文件；sdram_32b.v 是派生版（改动清单见它文件头），
> sdr_model.v 是参考工程原件（两者出处见 README）。
> 注入出来的变体放在 /tmp/sdram-neg/（跑完可以 diff 看注入了什么）。

## `devices/sdram/sdr_model.v`

### 原第 1–38 行

> sdr_model.v -- 64Mbit SDR SDRAM 行为模型（M12L64322A 类）
>
> 为什么自己写而不是找现成的
> 硬盘上没有可用的 SDR（非 DDR）SDRAM 行为模型：
> * `bck/FPGA-DDR-SDRAM-main.zip` 里那份是 **DDR** + AXI4 + Quartus，板子也不对；
> * LiteX 的 litedram 只有 PHY，没有独立的 SDR 颗粒模型；
> * nestang 用 Verilator 跑，SDRAM 是**假的**（memory_controller.v 里
> `ifdef VERILATOR` 那段就是 1024*1024*4 的字节数组）—— 也就是说
> 它的 SDRAM 控制器**从来没被真正的颗粒模型验证过**。这正是本测试的价值。
>
> 本模型刻意**独立于控制器**、并且**严格**：它按 SDR SDRAM 的真实命令真值表
> 译码，自己做地址译码、行激活/precharge、DQM 字节屏蔽、CAS 延迟、刷新计数。
> 只有一个例外：突发长度只实现了 1（控制器用的就是 1），这不是 1 就直接报错，
> 不静默糊过去。
>
> 物理规格
> 4 bank x 2048 row x 256 col x 32 bit = 64Mbit = 8MB
> 行地址 11 位（A[10:0]）、列地址 8 位（A[7:0]）、bank 2 位
> A[10] 在 PRECHARGE 时 = "all banks"，在 READ/WRITE 时 = auto-precharge
>
> 采样沿
> 颗粒在 **SDRAM_CLK 上升沿**采样命令/DQM/DQ。Tang Nano 20K 的方案是
> SDRAM_CLK = 180° 相移的 clk（PLL 的 clkoutp），所以 FPGA 在 posedge clk
> 驱动、颗粒在 negedge clk 采样，DQ 数据眼正好落在 FPGA 的 posedge 上。
>
> 检查项（都会累加到 errors 并打印）
> 1. 上电 200us 内不许发命令
> 2. LOAD MODE REGISTER 的 CAS 必须是 2/3，突发长度必须是 1
> 3. READ/WRITE 时该 bank 必须已有 open row
> 4. 同一 bank 在 row 未 precharge 前不许再 ACT
> 5. AUTO REFRESH 时所有 bank 必须已 precharge
> 6. 刷新间隔不许超过 4 * tREFI（rEFI = 15.625us），并记录最大间隔

## `devices/sdram/sdram_32b.v`

### 原第 1–78 行

> sdram_32b.v -- 32 位逻辑侧的 SDRAM 控制器（Tang Nano 20K 片上 64Mbit SDRAM）
>
> 来源与改动
> 从 nand2mario 的 sdram.v（/home/user/srcs/fpga-learn/sey/src/sdram.v，
> 即 NESTang 用的那份）扩展而来。**颗粒侧接口、状态机骨架、全部 T_xx/CAS
> 参数一行未改**，改动只有三处：
>
> (1) 逻辑侧数据通路 8 位 -> 32 位
> (2) 自动刷新从"外部喂 refresh 脉冲"改成"控制器内部按寄存器周期自己刷"
> (3) 命令编码收进 sdram_cmd() task（**纯可读性重构，时序/拍数不变**）
>
> (1) 数据通路
> 8 位原版                                 本版（32 位）
> ---------------------------------------  ---------------------------------
> din[7:0] / dout[7:0]                     din[31:0] / dout[31:0]
> 靠 addr[1:0] 选字节（off + next_dout）    去掉；字对齐，一次搬 4 字节
> 写：din 复制 4 份，DQM 只打开 1 个字节    写：din_be[3:0] -> DQM = ~din_be
> 读：DQM=0 读整字，再由 off 挑 1 个字节    读：DQM=0，直接给整字
> dout32（直接引 DQ，未寄存）               合并进 dout，不再单独引出
>
> 颗粒的 DQ 本来就是 32 位，一次事务物理上就搬了 4 字节。原版把逻辑侧切成
> 字节用，于是 SoC 上一个 32 位 `lw` 要发 4 次事务 = 20 拍；本版 1 次 = 5 拍。
> 带宽 5.4 MB/s -> 21.6 MB/s（27MHz、5 拍/次）。
>
> (2) 内部自动刷新
> 原版把刷新交给调用方（"4096 次 / 64ms，所以每 15us 喂一次"），而 busy 期间
> 拉 refresh 会被**静默忽略** —— 调用方拿不到任何反馈，症状是"跑一会儿才错"。
> 本版把计时器和仲裁都收进控制器：
> * 周期由 REF_PERIOD 寄存器配置（复位默认见 REF_PERIOD_DEFAULT）
> * 到点置 refresh_pending，控制器在**下一个 IDLE 拍**优先把它发出去
> * 也可通过 REF_FORCE 寄存器强制插一次
> 于是"刷新会不会被业务流量饿死"不再依赖调用方写对。
>
> (3) 命令编码收进 task
> 原来九处 `{SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_*;` 现在都是
> `sdram_cmd(CMD_*)`。**纯可读性重构**：还是非阻塞赋值、还是"开头默认 NOP、
> case 里覆盖"，时序和拍数与重构前逐字等价（task 上面的注释写了为什么）。
>
> 对外契约（集成时按这个来，比原版更严格一点）
> * **只有 `accepting == 1` 的那一拍才能发 `rd`/`wr`**。
> 刷新到期时 `accepting` 会变低（此时控制器会把刷新发出去），
> 所以"刷新绝不饿死"和"外部命令绝不丢失"这两件事同时成立。
> ⚠ 不遵守这条就会丢命令 —— 原版没有这个门，调用方只能靠猜，这正是
> 本项目实测丢过 335 次写的原因（见 README）。
> * `rd`/`wr` 是**脉冲**（一拍），`addr`/`din`/`din_be` 必须同拍有效。
> 命令被受理后立刻开始，没有等待队列。
> * 读：命令受理后第 4 拍 `data_ready` 拉高一拍，**就在那一拍** `dout` 有效
> （`dout` 是组合输出 = data_ready ? DQ : 上一次锁存值）
> * 写：没有"写完成"脉冲，靠 `busy` 落下判断
> * 一次事务（读/写/刷新）都是 5 拍完成，零流水、零重叠
> * 每次访问都带 auto-precharge，**行缓冲不复用**（连读同一行也要重新 ACT）
> * `addr` 是 23 位**字节**地址，但 bit[1:0] 被忽略（必须字对齐）
> * `din_be[3:0]`：1 = 该字节参与本次写（be[0] 对应 DQ[7:0]）。
> be=4'b0000 是一次"什么都不写的写"，仍然占 5 拍
> * 需要 180° 相移的 clk_sdram（PLL 的 clkoutp）驱动 SDRAM_CLK
>
> 配置 / 状态寄存器（同 clk 域，单拍写、组合读）
> 0x0 REF_PERIOD  RW   自动刷新周期，单位 = clk 拍。0 = 关掉自动刷新。
> 复位默认 = REF_PERIOD_DEFAULT
> 0x1 REF_FORCE   W1P  写 bit0=1 -> 尽快插一次刷新（被服务后自清）；读回恒 0
> 0x2 STATUS      RO   [0] busy  [1] init_done  [2] refresh_pending
> [3] force_refresh  [4] refresh_active  [7:5] state
> 0x3 REF_DONE    RO   累计完成的自动刷新次数（32 位回绕）
>
> ⚠ 写是单拍同步写；**读是寄存输出、有 1 拍延迟**（理由见下面"配置/状态寄存器"）。
> 调用方：把 cfg_addr 摆好、保持至少 1 拍，下一拍再取 cfg_rdata。
>
> ⚠ REF_PERIOD 是**拍数**，不是微秒。换算：
> 15.625us（tREFI，4096 次 / 64ms）@27MHz = 421.9 拍
> 默认 384 拍 ≈ 14.2us，留了约 9% 余量。
> 换主频 / 换颗粒时必须重算这个默认值。

### 原第 175–189 行

> 命令编码：{nRAS, nCAS, nWE} 这三根线合起来就是 SDRAM 的命令真值表
>
> 为什么收成一个 task
> 状态机里原来一行一条 `{SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_*;` 写了
> 九遍 —— 每行都在重复"这三根线是一组命令"这件事，而且命令一多就容易在某个
> 分支里只拉两根线。收进 task 之后，状态机里读到的是"发什么命令"，不是
> "哪三根线怎么拉"。
>
> 时序、拍数、优先级**一个字没变**：
> * 还是非阻塞赋值（`<=`），和原来逐字等价；
> * 每个 always 块开头先发 CMD_NOP、case 里再覆盖 —— 同一 always 块里
> 后写的非阻塞赋值优先，与原版"默认 NOP + 各分支覆盖"的写法一致。

### 原第 205–211 行

> 内部自动刷新：计时器 + 仲裁
>
> ref_cnt 数到 ref_period 就把 refresh_pending 置起并停表；控制器在下一个
> IDLE 拍优先把它发出去（refresh_issued），然后 pending/计数器一起清零。
> ref_period = 0 时整个自动刷新关掉（REF_FORCE 仍然可用）。

### 原第 267–272 行

> 收命令：**刷新优先**，然后是外部的读/写
>
> 刷新优先在这里是安全的：refresh_req 期间 accepting=0，调用方不会在
> 这一拍发命令，所以"优先"挤不掉任何外部命令。

### 原第 296–300 行

> 读：cycle  / 0 \_/ 1 \_/ 2 \_/ 3 \_/ 4 \_/ 5 \_
> cmd         |Act | Read| NOP | NOP | _next_
> DQ                          | Dout(32b) |

### 原第 317–321 行

> 写：cycle / 0 \_/ 1 \_/ 2 \_/ 3 \_/ 4 \_/ 5 \_
> cmd        |Act |Write| NOP | NOP | _next_
> DQ                | Din(32b)  |

### 原第 384–393 行

> 配置 / 状态寄存器
>
> 读数据是**寄存输出**，不是组合 mux 直通。
> 理由：`cfg_addr` 是从总线/适配器过来的，若把 case 的组合结果直接送到模块外，
> 就等于给"地址 -> 译码 -> 读数据 -> 总线"接了一条跨模块的长组合路径，
> 会顶到 fmax。寄存一拍把这个路径截断在模块内部。
> 代价：**读有 1 拍延迟** —— `cfg_addr` 必须保持至少 1 拍，随后 `cfg_rdata`
> 才是它对应的值。调用方按"下一个时钟周期取数"来写即可。

### 原第 427–433 行

> 上电 200us 延时 -> cfg_now 单拍脉冲
>
> ⚠ 原版这里写的是 FREQ/1000*200/1000。换算下来确实是 200us 的拍数，但式子的
> 量纲是乱的（FREQ/1000 是 kHz，*200 再 /1000 又除回去了，纯属凑对）。
> 本版写成 FREQ/1_000_000*200（= us 数），27MHz -> 5400 拍，与原来一致。

## `devices/sdram/sdram_dev-tb.v`

### 原第 1–32 行

> sdram_dev-tb.v —— SDRAM 独立设备（握手总线从机）测试台
>
> 被测层次
> 本测试台自己当**主机**，按 agent/握手总线协议.md 的顺序直连设备：
> 等 ready → 抬 valid → 等 done（此刻收 rdata）→ 撤 valid → 等 ready
> **不引入 bus_reg_slice / 北桥 / CPU** —— 这一轮只做"设备本身"。
>
> DUT = sdram_dev
> = hsb_sdram_win（**窗口层**：字节地址 + 非对齐可用）
> → hsb_sdram（字级：对齐字 + 字节使能）
> → sdram_32b（参考工程原件）
> + hsb_sdram_cfg（配置口，独立端口）
> 颗粒行为模型 sdr_model 是**独立写的严格模型**，它自己检查命令真值表、
> 行激活/precharge、DQM 屏蔽、CAS 延迟、刷新间隔是否超过 tREFI —— 也就是说
> 刷新有没有被业务流量饿死，是**颗粒**说了算，不是适配器自己说。
> 另外它内部的存储阵列还兼当"地址/窗口对不对"的独立裁判（见 chk_model /
> rd_win_chk / wr_win_chk）：只做 write-then-read 抓不到地址错与移位错。
>
> 时钟
> clk       = 27.0MHz（周期 37.04ns）
> clk_sdram = ~clk（180° 相移，对应参考工程 PLL 的 clkoutp）
> 颗粒在 SDRAM_CLK 上升沿采样，正好落在 clk 的下降沿。
>
> 每笔事务都带看门狗
> 等 ready / 等 done 都有拍数上限；超时说明总线挂死（真机上就是整机停住），
> 直接判 FAIL 并退出。负例 1（ready 不带 accepting → 刷新窗口里命令被丢）
> 就是靠这条看门狗报红的。

### 原第 132–136 行

> 主机模型：一笔数据口事务
> 与协议文档的主机顺序一致；t_a..t_b 量的是"抬 valid 那一拍到看到 done
> 那一拍"的拍数（就是设备对主机呈现的延迟）。

### 原第 205–214 行

> **独立裁判**：和颗粒模型内部的存储阵列对拍
>
> 为什么需要它：只做"写进去再读回来"是抓不到**地址位接错**的 ——
> 只要读写走的是同一个错地址，write-then-read 永远自洽。
> 本任务直接查颗粒模型里那个字：写 addr 必须落在
> bank = addr[22:21] / row = addr[20:10] / col = addr[9:2]
> 的位置上。地址位接反/移位/漏接，这一条立刻露。
> （第一版测试没有这一条，负例 nc3 就是靠它才报红的。）

### 原第 239–249 行

> 窗口语义（非对齐）的**独立裁判**
>
> 期望值不是"再读一遍设备"算出来的（那只能证明自洽），而是从两个地方来：
> * 读：直接从**颗粒模型的存储阵列**取 A/B 两个字，按窗口定义自己拼
> window = (A >> 8*off) | (B << (32-8*off))
> * 写：逐字节核对颗粒阵列 —— be[k]=1 的字节必须等于 d 的对应字节，
> be[k]=0 的字节必须**一个都没变**（含没被碰到的那个字）
> 窗口定义见 hsb_sdram_win.v 文件头，与 ram_win_adapter.v 逐字一致。
> ⚠ tag 必须是 **ASCII**：中文串经任务端口传会被 iverilog 弄成乱码（实测）。

### 原第 349–353 行

> 失败即退出（负例跑起来就是靠这个报红，不必把后面全跑完）
> ⚠ 不要给它加 input 传字符串：中文串经任务端口传会被 iverilog 弄成乱码
> （实测 "等 req_ready..." 变成 "????? req_do..."），所以消息在调用点打。

### 原第 366–372 行

> 协议契约检查（每拍，查**设备自己的**信号，不看主机侧）
> (A) 设备空闲、控制器能接单时，req_ready 必须**已经**抬起来 ——
> 即 ready 是组合的、不等 valid（ready 打拍会让主机拿到过期 ready）
> (B) req_done 是**电平**：拉高后、主机撤 valid 之前不许自己落下
> (C) req_done=1 期间 req_rdata 必须稳定

### 原第 514–518 行

> [5] 窗口契约：设备只吃 addr[22:0]（窗口须按 8MB 对齐）
> 同一块内偏移在 0x0080_0000 / 0x0100_0000 这些"别名页"上必须命同字，
> 且不能串到隔壁字。自己写自己读，不依赖前面测试留下的数据。

### 原第 607–612 行

> [8] 小刷新周期压力：REF_PERIOD=48 拍（1.8us）
> 300 笔读写混合，**每一笔都必须完成、数据必须对**
> —— 这条就是"刷新不会丢命令 / 不会被饿死"的正面证据；
> （负例 1 去掉 ready 的 accepting 门控，就会在这里挂死）

### 原第 640–645 行

> [9] 计时
> 量的是**主机看到**的延迟：抬 valid 那一拍到 done 那一拍。
> 拍数是 t_b - t_a，两者都取在时钟沿上，所以是整数拍。

## `devices/sdram/sdram_dev.v`

### 原第 1–44 行

> sdram_dev.v —— SDRAM 作为**一个独立总线设备**的封装
>
> CPU/DMA → bus_reg_slice → north_bridge ──┬─→ hsb_sdram_win（窗口层）
> │        ↓
> │   hsb_sdram（字级）
> └─→ hsb_sdram_cfg  （配置口）
> ↓
> sdram_32b → 颗粒
>
> 端口语义
> 数据口 d_*：**字节窗口语义**（与 ram_win_adapter 逐字一致）
> 读：返回从 req_addr 起的 4 个字节，小端装进 req_rdata[7:0..31:24]
> 写：req_byte_en[k]=1 时把 req_wdata[8k+7:8k] 写到字节地址 req_addr+k
> req_addr[1:0] 只是字节指针 —— **非对齐访问可用，由设备保证**
> ⚠ 为什么必须这样：cpu_2bus_ver.v:118-121 只按 req_byte_en 做掩码、
> **不做移位**，移位是设备侧的活（ram_win_adapter.v 头 6~12 行写明）。
> 地址取 [22:0]，窗口须按 8MB 对齐；字 idx+1 在窗口顶端**自然回卷**。
> 配置口 c_*：4 个寄存器，偏移 req_addr[4:2]，0x10..0x1C 严格读 0/写忽略
> 两个口**完全独立**：配置口不依赖控制器初始化完成（上电后立刻能写
> REF_PERIOD），数据口在初始化完成前 ready=0。
>
> 时钟
> clk_sdram 必须是 clk 的 **180° 相移**（参考工程用 PLL 的 clkoutp），
> 直接驱动 SDRAM_CLK 脚。本仓库顶层目前没有 PLL —— 接 SoC 时这是必须先
> 解决的一件事（参考工程 gowin_rpll/gowin_rpll.v 就是为这个存在的）。
> 仿真里 clk_sdram = ~clk 即可。
>
> 复位
> 本仓库约定 rst 高有效（soc_v2 的 rst 就是高有效、上电约 256 拍）。
> sdram_32b 用低有效 resetn，这里取反给它。
> ⚠ sdram_32b 内部还有自己的 **200us 上电等待**（27MHz → 5400 拍），
> 与 soc 那条 256 拍复位链是**串行**的：从上电到 SDRAM 可用约 200us。
> 这期间数据口 ready=0，CPU 若访问 SDRAM 会停住 5400 拍。
>
> 资源（待实测）
> sdram_32b 参考工程实测约 1000~1200 LUT 类单元 + 630 FF + 0 BSRAM；
> 本封装的两个适配器另加约 60~100 LUT / 60 FF。资源富余（HEAD 是
> LUT4 64% / BSRAM 63%），BSRAM 不占是关键。

### 原第 89–92 行

> 调试/监控（可选接 LED 或 ILA）
> ⚠ 不用层次引用去掏 u_ctrl 内部的 init_done（RTL 里是坏味道，也没有
> 官方端口）。这两个信号足够表示"控制器现在什么状态"：
> accepting=1 表示已经过了上电 200us + 配置序列、且不在刷新窗口里。

### 原第 144–151 行

> 端口层次（从外到内）
> d_*  ：**窗口语义**（字节地址 + 非对齐可用）—— 与 ram_win_adapter 一致，
> 这是 CPU 线性窗口要的口径（cpu_2bus_ver.v:118-121 按 byte_en 掩码、
> 不做移位，移位必须由设备侧做）
> w_*  ：字级（对齐字 + 字节使能）—— 内部层次，也是 hsb_sdram 那套已测过的契约
> c_*  ：配置口

## `devices/sdram/sdram_timing-tb.v`

### 原第 1–12 行

> sdram_timing-tb.v —— 排查用：对齐读 / 非对齐读，逐拍打印**两层**内部时序
>
> 打印设备口（窗口层）与字级层两级的 valid/ready/done + 控制器状态，
> 用来把"对齐 7 拍 / 非对齐 15 拍到底花在哪"数清楚，别猜。
> （第一版就是靠它发现"写比读多 1 拍"是 busy 落下晚一拍的采样延迟。）
>
> 跑法：
> iverilog -g 2012 -s sdram_timing_tb -o /tmp/tt.vvp \
> sdram_32b.v sdr_model.v hsb_sdram.v hsb_sdram_cfg.v hsb_sdram_win.v \
> sdram_dev.v sdram_timing-tb.v && vvp /tmp/tt.vvp

