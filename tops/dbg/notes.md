# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tops/dbg/Makefile`

### 原第 1–61 行

> Tang Nano 20K 板级构建 —— 带硬件调试模块（DM）的 CPU
>
> cd tops/dbg && make              综合+布局布线+打包 (产物默认在 /tmp)
> make build_save=1                产物落到 build/ 留档（要烧写/复用比特流时用）
> make just_run                    下载到 SRAM（掉电即失）
> make flash                       烧到 Flash（掉电保留）
> make check                       iverilog 语法/连接检查
> make dbg-sim                     DM 的仿真自查（不需要板子，111 项检查）
> make user_flags="-D CLK_DIV2"    CPU 时钟二分频到 13.5MHz（⚠ 实测板上不出时钟，仅作对照）
> make user_flags="-D USE_USART"   带上片上 usart
> make full                        全功能：**用户 UART + 乘除法 + 总线寄存器片**
> + **上电缺省程序 = boot/ 的 TF 卡 bootloader**
> （卡后端 = **SD 原生模式 4-bit**，41.2 KB/s）
> （= user_flags="-D USE_MULDIV -D USE_USART -D BUS_PIPE"，
> 省得每次敲那串引号；`make full just_run` 也行）
> make full mkboot_defs=           程序不变，卡后端换回 **SPI 模式**（只有 4.16 KB/s）
> make full prog=<别的 hex>        换掉上电缺省程序（命令行给的 prog 永远优先）
> make full bus_pipe_flag=         同上但**不带**总线寄存器片
> （27MHz 直连、只要吞吐、不要时序余量时用）
> ⚠ 构建日志**默认开**：yosys/nextpnr/gowin_pack 的
> 完整输出会同时写一份到
> $(BUILD_DIR)/pico_dbg_build.log
> （默认 /tmp/myrisc-build/dbg/，build_save=1 则在 build/）。
> 加 `log=0` 关掉。见根 Makefile 的「构建日志」一节。
>
> make user_flags="-D DBG_BOOT_HALT"
> **上电就让 CPU 停着**，等调试器发话。
> 默认是上电就跑 RAM 里的缺省镜像（下面有说明）。
> ⚠ 是**综合期**行为 —— 上电状态没有运行期的做法能改。
> ⚠ 带上它之后 `tbs/dbg-tb.v` 会挂：那支 tb 假定
> "复位后 CPU 在跑"（它靠这个验 NOT_HALT）。
> 所以这个开关只给板子用，别拿它跑 dbg-sim。
>
> 默认时钟：pin4 的 27MHz **直连**（dbg_reload=233），与 tops/blinky 一致。
> ⚠ 那段"fmax 只有 21.43MHz、27MHz 是超预算"的账已经过期：门控时钟早换成
> 时钟使能，再加上总线寄存器片与北桥并行译码，fmax 在 2026-10-09 那一轮的
> 最后一次提交（cfb7cf8）上摸到过 **61.85MHz**。
> ⚠ 61.85MHz 是这套 SoC **目前能摸到的上限，不是当前值**：它之后加的寄存器组
> （32 组）/ CSR 指令 / 调试器 CSR 窗口把密度顶了上去。HEAD（2026-10-11，
> /tmp/myrisc-build/dbg/pico_dbg_build.log）实测 **46.42MHz** —— 27MHz 下
> 余量 1.72x，而且 21.54ns 里有 15.67ns（**73%**）是布线、不是逻辑。
> 详见 pico_dbg_top.v 顶部与 `bus_pipe_flag` 那一段。
>
> 本板卡与 tops/blinky 的差异有四处：
> 1. 顶层 pico_dbg_top.v：多引出 dbg_rx/dbg_tx，rst 换成验证过的 88；
> 2. 约束 dbg.cst：新增 pin 70/69；
> 3. 固定打开 -D DBG（见下面的 extra_flags），并因此把 DM 的源文件
> （tops/dbg/dbg.v；devices/std-uart/* 已在根 Makefile 的 rtl_srcs 里，不再重复）
> 并进源文件清单 —— 用 board_extra_srcs，必须在 include 之前给（递归变量）。
> 4. 产物名前缀换成 pico_dbg，免得和 blinky 的产物在 /tmp 下混在一起。
>
> 程序镜像：prog 指定的 hex 会在综合前拷到 /tmp/main.hex，作为**上电缺省镜像**
> （wide_ram.v 的 $readmemh("/tmp/main_words.hex")，需 -D RAM_INIT）。默认是
> `tops/dbg/prog/led_flow.s`（流水灯）—— 它往 0xFFFF_F800（偏移 -0x800）写 ODR[3:0]，
> 而 ODR[3:0] 被镜像到 led[3:0] = pin 15..18，所以上电就能看到 4 颗 LED 依次流动、
> 首尾相接，一眼看出跑没跑（见下面的 board_asm）。
> 注意：这里的镜像**不是**唯一的程序来源，日常迭代走主机下载（HALT → BURST_W → RESET），
> 下载只是把 RAM 覆盖掉。
>
> 源文件清单、工具链与 Gowin 规则都在仓库根 Makefile 里，本文件只描述板级差异。
> 相对路径以「执行 make 的目录」为基准，故须在本目录内执行。

### 原第 80–86 行

> -D DBG 固定加上；其它开关用 user_flags 传，**不要直接覆盖 extra_flags** ——
> 那样会把 -D DBG 冲掉，DM 会被整块裁掉，现象是"串口完全没反应"，很难查。
>
> P3：**不再有 `-D BUFG_CLK`**。停机机制已经从"掐时钟"换成"时钟使能"，
> soc_v2 里那句 `clk | dbg_stop` 整条撤掉，也就没有需要推全局网的门控时钟了。
> （历史：门控结果不推 BUFG 会让 nextpnr 直接报 hold 违约出不了比特流，
> clk-skew -1.96ns。那条记录留在 doc/debug-system-design.md §7.3。）

### 原第 88–124 行

> ── `make full`：用户 UART + 乘除法 + 总线寄存器片 ──────────────────────
> 必须在下面那行 `extra_flags :=` **之前**，因为它把 $(user_flags) 在这一刻
> 就拼死了。
>
> ⚠ 为什么按 MAKECMDGOALS 判、而不是写 target-specific 的 user_flags：
> `:=` 是立即展开 —— 解析到 extra_flags 那行时 $(user_flags) 已经被替换成
> 当时的值；target-specific 变量要等执行 recipe 才生效，赶不上。
> 所以只能在解析期就把 user_flags 补上。这样 `make full`、
> `make full just_run`、`make full build_save=1` 三种用法都成立
> （target-specific 的写法只有第一种成立）。
> `override` 是为了在有人同时给了 `user_flags=...` 时**追加**而不是被顶掉。
>
> ── 为什么 BUS_PIPE（总线寄存器片）进 full（2026-10-09）──────────────────
> 当时实测收益很大：它在「主机（CPU/DM/DMA）↔ 北桥主机口」之间插一级
> **对称的整条事务缓冲**，把跨 4 个模块的组合锥切断。
> fmax          39.73 -> 61.85 MHz   （+56%）
> 最长结构路径   27 -> 23 级（北桥前缀）、24 -> 12 级（perr 链）
> ⚠ 61.85MHz 是 2026-10-09 那一轮**最后一次提交（cfb7cf8）**的实测，至今仍是
> 这套 SoC 摸到过的**上限** —— 它**不是 HEAD 的数字**。HEAD（2026-10-11）实测
> 46.42MHz：逻辑比当时还短（7.87 -> 5.87 ns），布线却长了（13.32 -> 15.67 ns）；
> 资源涨上去（LUT4 61% -> 66%）之后摆不开，赚的那点被长途走线吃了回去。
> 所以 BUS_PIPE 现在**还赚不赚值得再验一次**，单变量：
> make full bus_pipe_flag=
> 61.85MHz 对应 27MHz 直连板上余量 2.29x（**那是上限**；**HEAD 实际是 1.72x**）。
> 这块板子历史上就吃过"分析只有 21.43MHz 却按 27MHz 在跑"的亏
> （见 pico_dbg_top.v 的时钟账）。
>
> ⚠ **代价必须一起记住**：每个总线事务 +1 拍（取指 / load / store / DMA 全中），
> CPI 11.08 -> 12.08（+9%）。所以 **27MHz 直连下吞吐反而是降的**
> （2.44 -> 2.24 MIPS）。寄存器片的盈亏平衡时钟是
> 27MHz × 12.08/11.08 = 29.4 MHz
> 也就是说这一条是要**与"上 rPLL 提频"配套兑现**的。
> ⚠ 两种配置都必须能编（它是 `ifdef`），所以要留一个关掉的开关 —— 见下面的
> `bus_pipe_flag`，用法与根 Makefile 的 `ram_init_flag` 一致。
>
> 关掉它（只跑 27MHz 且只要吞吐时）：
> make full bus_pipe_flag=

### 原第 131–143 行

> ── `make full` 的**上电缺省程序**：boot/ 的 TF 卡 bootloader（2026-10-17）────
> `make full` 出的比特流默认带的就是 boot/bootloader.c：上电先从**板载卡槽**
> 读 MAIN.EXE 搬到 0x4000、再跳过去执行（见 boot/README.md）。于是烧完就是
> "插卡即跑"，不必再手敲 `prog=boot/build/bootloader.hex` —— 那本来是 README §0
> 里"出厂形态"的手工步骤，现在它是 `make full` 的默认。
>
> ⚠ 只在 `full` 上生效：默认的 `make` / `make bit` 仍是 led_flow.s 流水灯
> （"上电一眼看出跑没跑"的习惯不变）。判法与上面 user_flags 那段同源 —— 都
> 必须在 include 根 Makefile **之前**定下来：`$(synth_file): $(board_srcs) $(prog)`
> 的依赖列表是解析时就展开的，之后再改 prog 只改得到 recipe、改不到依赖。
>
> ⚠ 这里用 `:=` 定死，但**命令行给的 prog= 依然赢**（make 的规矩），
> 所以 `make full prog=...` 这种老用法照旧管用；mkboot_defs 同理。

### 原第 146–150 行

> 卡后端**默认 = SD 原生模式 4-bit**（板上实测 41.2 KB/s，SPI 只有 4.16 KB/s）。
> ⚠ 注意这不是 mkboot.sh 自己的默认（那个是 SPI）—— 上板要的是快的那条，所以
> 这里显式给。要回到 SPI：`make full mkboot_defs=`
> ⚠ 换协议必须给卡**断电**（拔出来再插回去）：SPI 是单向门。开发期若下过 SPI 版
> bootloader，切到这份默认镜像后要先把卡重新拔插一次，详见 boot/README.md §0b。

### 原第 166–177 行

> ── 换开关要能触发重综合 ────────────────────────────────────────────────
> 根 Makefile 里的 `$(synth_file)` **只依赖源码**，不依赖 extra_flags。于是
> "先按默认综合过、再 make full" 会得到 `Nothing to be done for 'bit'` ——
> 跑的还是旧比特流，而现象是"开关好像没生效"，这种坑很难往这儿想。
>
> 做法：把 extra_flags 编成一个短标签（md5 前 8 位）当 stamp 的**文件名**。
> · 开关变了   -> 算出的是另一个文件名 -> 那个 stamp 不存在 -> 建出来（比
> syn.json 新）-> 逼 syn.json 重做一次；
> · 开关没变   -> stamp 一直在、也不算 out of date -> 不会平白重综合。
> 注意**不要**给 stamp 挂 FORCE：那会让它每次都被"重做"，于是 syn.json
> 每次都被判成过期（recipe 跑过 = make 认为目标更新了），就变成每次都重综合。
> stamp 放 BUILD_DIR 下，跟着 build_save 走（默认 /tmp，不入库）。

### 原第 185–198 行

> ── `make full` 上电缺省程序的构建规则：boot/bootloader.c -> $(mkboot_hex) ────
> ⚠ 规则必须写在 include **之后**：`$(assembler)` / `$(QBE)` 是在根 Makefile 里
> 定义的，写在 include 之前，依赖列表会在解析时展开成空串 —— 工具改了不重编，
> 而且**静默**（根 Makefile 顶部「汇编器」一节记的就是这个坑）。
>
> ⚠ 指**源码** boot/bootloader.c，不是现成的 boot/build/bootloader.hex：后者是
> 中间产物（.gitignore 掉了），拿它当默认程序会踩"改了 .c 却跑旧二进制"的老坑。
> 这里让 make 自己从源码重出，并且把该管的依赖都挂上：
> · devices/ 下的头文件 —— bootloader 是 C 编出来的，改 .h 会改二进制；
> · crt0.s             —— 栈顶与入口就写在这里面；
> · $(QBE)             —— myrisc32 后端是我们自己改的，qbe 二进制一变代码
> 生成就可能变（cproc 是第三方、极少动，与根 Makefile
> 的 full_c_compile 一致，不做依赖）。
> 少挂哪一条，症状都是"改了源码，刷进去的还是旧 bootloader"。

### 原第 206–214 行

> 做法：**每次都重编**（bootloader 是 C，秒级），但**只有字节变了才动 $(mkboot_hex)
> 的时间戳**（先出 $@.new，与旧文件 cmp 相同就丢掉）。于是：
> · 程序/开关/工具链真变了 -> 时间戳更新 -> 逼综合，这正确；
> · 什么都没变           -> 时间戳不动  -> 不重综合，也正确。
>
> 为什么不用上面 FLAG_STAMP 那套「按值换 stamp 文件名」：$(mkboot_hex) 的**路径不随
> mkboot_defs 变**，A 后端 -> B 后端 -> 再切回 A 时，A 的 stamp 一直是那个旧时间戳，
> make 会认为 hex 比它新而**不重编** —— 结果是拿到 B 的字节、却当成 A 在跑。
> 换成"重编 + cmp"就与时间戳的历史无关，任何来回切都成立。

## `tops/dbg/dbg.v`

### 原第 1–89 行

> dbg.v —— 片上硬件调试模块（DM）
>
> 定位
> 把 tops/uart-mem 那个"UART 控内存"原型提拔成 SoC 内部的一个**第二总线主机**，
> 并补上"让 CPU 停住 / 单步 / 读改写状态 / 下断点"的能力。本模块做四件事：
> 1. 收/发带校验和的 UART 帧（链路层）
> 2. 以握手总线主机的身份读写内存（总线层）
> 3. 控制 CPU 的执行（时钟使能 / 复位 / 步进 / 断点）
> 4. 通过**侧带口**读 CPU 状态、写通用寄存器与 PC（不占总线）
> 不做：微码写入、trace —— 那是 P4/P5 的事。
>
> P3 的两处大改（对应 doc §3.1b / §3.4 / §3.5 / §3.7）
> * **停机从"掐时钟"改成"时钟使能"**：本模块不再输出被门控的时钟，而是输出
> `cpu_ce`（1 = CPU 走一拍）。于是 DM 与 CPU **同一个 clk 域**，
> 断点比较器、状态采样全都不是跨域 —— 这是先做 P3.0 再做好后面几步的理由。
> * **停机点统一钉在 `mc_mpc == 4`**：那是取指公操作的最后一行，展开后
> **不含 `req_valid`**（总线上那一拍是闲的），而且 oem.hex 里所有指令入口都
> ≥ 5，所以它只在指令边界出现。断点 / STEP_INST / RUN_UNTIL 三者因此收敛到
> 同一个"PC 指向即将执行的指令、总线干净"的状态。
>
> 帧格式（与 tops/uart-mem 完全一致，小端）
> 请求 10 字节： op(1) | addr(4) | data(4) | sum(1)
> 响应  6 字节： status(1) | data(4) | sum(1)
> sum = 帧内除 sum 自身以外所有字节之和 & 0xFF
> 帧首收到不属于已知 op 集合的字节就丢掉、留在帧首（重同步）。
>
> 命令集（P3 之后）
> 0x00 PING      data = 0x0011_4514
> 0x01 ID        data = {caps[15:0], ver_major, ver_minor}
> 0x02 STAT      data = 状态字（见 status_word）
> 0x03 DMCFG     addr = 运行看门狗上限（0 = 关），data = 0
> 0x04 CON       data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}（见下）
> 0x10 LB        data = {24'h0, mem[addr]}
> 0x11 RREG      addr = 状态索引（见 doc §3.4），data = 该状态字
> 0x20 SB        data = {24'h0, 写入的那个字节}
> 0x21 WREG      addr = 寄存器索引 0..15，data = 值（写后回读）
> 0x30 HALT      flags[0]=1 → 同步停机（跑到下一个 mpc==4）
> 0x31 RESUME    flags[0]=1 → 连从机一起复位（等价 0x32 flags=1）
> 0x32 RESET     flags[0]=1 → 连从机一起复位
> 0x33 SETPC     addr = 新 PC（同时复位微码时序）
> 0x34 STEP      addr = 条数/拍数，data[1:0] = 粒度 0=cycle 1=micro 2=inst
> 0x35 RUNTO     addr = 目标地址，data[1:0] = 断点槽；跑到它命中
> 0x40 BURST_W   addr=基址、data=长度；随后连续 len 个字节
> 0x41 BURST_R   addr=基址、data=长度；头 6 字节 + len 字节载荷 + {status,sum}
> 0x42 REGDMP    addr=起始索引、data=字数；头 + cnt*4 字节 + {status,sum}
> 0x50 BPSET     addr = 比较地址，data = {type[7:0], flags[7:0], slot[15:0]}
> 0x51 BPCLR     data = slot
> 0x52 BPCTL     addr = slot → 控制字
> 0x53 BPADDR    addr = slot → 比较地址
>
> 调试控制台（P3.5，doc §3.8）—— 程序 -> 主机方向的字符输出
> 软件执行 `csrrw r0, rs, r0, 15` 把 R[rs] 的低 8 位写进 **CSR 15**；CPU 不为
> 这个号做任何事，只是把指令侧 CSR 写的三根线（csr_we / csr_sel / csr_d）
> 引到本模块，本模块判"号 == 15 且写脉冲的上升沿"就捞走这个字符。
> 软件用 `csrr rd, r0, 15` 读 bit0 作为反压：1 = 上一个字符已被主机取走。
>
> * **没有 FIFO**：只有一个字节的暂存 + 一个 pending 位。主机用 0x04 CON 把
> 字符取走；取走前程序若不等 ready 再写，新字符会覆盖旧的并计入"丢弃计数"。
> * `con_ready` 的语义：**主机在看着的时候**（最近 ~150ms 内发过 CON）才等于
> `!pending`；没人看的时候恒 1 —— 这样上电自跑的程序不会被没人读的控制台
> 拖慢（字符直接丢，计数）。软件侧再有一道有界等待兜底（见 dbg_con.s）。
> * CON 是**读清**（非幂等）的：响应回出去的同时 pending 被清。主机**不要重传**
> 它 —— 丢一帧就丢一个字符，这对调试输出是可接受的（与其它命令的"整笔重发"
> 规矩不同，见 dbg_host.py 的 con_read）。
> * CON 不碰总线，所以 CPU 跑着（哪怕正卡在 `dbg_putc` 里等 ready）也能答。
>
> 状态码：00 OK / 01 SUM_ERR / 02 BAD_OP / 03 TMO / 04 BAD_ADDR / 05 NOT_HALT
> 06 OWN / 07 RDONLY / 08 RUN_TMO / 09 ABORT
> **0x80 = 异步事件帧**（断点命中/看门狗/打断主动上报，见下）
>
> 异步事件：`status >= 0x80` 表示"这是事件不是响应"。主机只需记住
> "任何 status>=0x80 的帧都是事件"，就不需要给帧加序号。现有状态码全在
> 0x00-0x09，两个集合不重叠。DM 只在空闲（P_WAIT 且帧收齐前）发事件，
> 信息同时也在 STAT 里，轮询永远拿得到。
>
> 安全规则
> * 所有碰总线的命令都要求 `debug_stop == 1`（否则回 ST_NOT_HALT）。
> * 地址**不自己判**"已分配"，交给北桥（见原注释）。
> * 帧收了一半超时就静默丢弃；流式块中途超时必须回 ST_TMO。
> * **运行期间的字节 = 打断**：`frame_rx_en` 在 rm != STOP 时为 0，
> 所以那些字节不会被当成帧首，而 `rx_valid` 直接中止本次运行（Ctrl-C）。

### 原第 145–153 行

> CSR 侧带：DM 直接读写 CSR（地址窗 0x20-0x2F = CSR 0-15）。
> dbg_csr_re：DM 正在取 CSR 值。cpu 用它选 dbg_val 的 CSR 分支。
> **不能只看 dbg_idx 的窗口** —— 必须同时限定在下面那几个 pst 状态里
> （和 dbg_rf_re 同一套理由）：否则 dbg_idx 停在 0x2x 时，别的状态会
> 读到 CSR 而不是它该读的那一项。
> ⚠ 从 2026-10-11 起它**不再**参与 CPU 的 csr_sel —— 那会让 dm.pst 组合
> 地进 CPU 数据通路，长出 DM→CPU→DM 的最长锥（见 cpu 的 csr_decode）。
> dbg_csr_we：单拍写脉冲。⚠ 它**不进 cpu_ce**（见 soc_v2.v 与 cpu 的
> ctx_r），所以停机期间写一个 CSR 只动那一个寄存器，mpc 一概不动。

### 原第 158–161 行

> 调试控制台（P3.5）：CSR 15 的写侧带 + ready 位
> csr_iwe/iidx/iwd 是 CPU 指令侧 CSR 写的那三根线（csr_we/csr_sel/csr_d）。
> 号是不是 15 在这里判（不在 CPU 判 —— 免得"什么号算控制台"出现两份真相）。
> con_ready 是给 CPU 读 CSR 15 用的：1 = 上一个字符已被主机取走。

### 原第 374–378 行

> 断点命中槽位的**快照**（2026-10-09）：见 FSM 里"断点停机拆成两拍"那一段。
> 停机那一拍只把命中槽位锁下来，下一拍才用它算 reason/code/mask。
> 动机：mc_mpc 是 negedge 寄存器，凡是从它出发到 posedge 触发器的路径
> 只有**半个周期**预算，而 bp_sel -> bp_type[] -> bp_reason 那段（约 3 级）
> 本来就在这条跨沿路径上。

### 原第 392–404 行

> 调试控制台（P3.5，doc §3.8）
> 一个字节的暂存 + pending 位，**没有 FIFO**。字符来源是 CPU 指令侧
> CSR 写（号 == 15）；去向是 0x04 CON 命令的响应。
>
> 为什么需要 con_idle / con_ready：没有 FIFO 就一定得有一方等另一方。
> 这里让**软件**等：`csrr` 读 CSR 15 的 bit0，为 1 才 `csrrw` 写下一个字符。
> 但如果没人读（上电自跑、主机没 attach、或 attach 了但没在 `con` 里看），
> 让程序一直等就等于把目标挂死/拖慢。所以：
> con_ready = !con_pend || !con_watching
> `con_watching` = 最近 CON_IDLE_MAX 拍内收到过 0x04 CON（主机在看着）。
> 没人看时 ready 恒 1，字符直接丢（计数），程序全速跑。

### 原第 443–447 行

> CPU 走一拍的条件：不在停机态，或者正在"只写一个寄存器/改一次 PC"。
> ⚠ 后两项在停机期间**单独**放一拍：cpu 的 mcode_ctrl 仍拿 ce=0，所以 mpc 不动。
> ⚠ `| rst` 不能省：复位必须以**时钟沿**生效。若上电状态是停着
> （见下面 DBG_BOOT_HALT），`rm != RM_STOP` 就是 0，光靠它复位期间
> 一拍都不走，板上就表现为上电完全没反应。

### 原第 450–458 行

> 断点比较（组合）
> ⚠ PC 断点必须用**组合的 `dbg_mpc == 1`**，不能用 get_instr_opcode：
> 后者是寄存器，在 DM 采样它的**同一拍**才置 1，DM 只能看到旧值 0 ——
> 用它就会晚半拍，那时 PC 已经 +4、mpc 已经跳到 entry，
> 停机状态变成"PC 指向下一条却停在指令中间"，显示出来的 PC 全是错的。
> ⚠ 2026-11 取指预取把取指公操作压到 2 个字（mpc 0..1），停机点跟着挪到 1。
> 字序见 mcode_srcs/00-0-ifetch-public-operate-nop。

### 原第 505–508 行

> 槽类型 -> 停机原因。它只吃**配置寄存器** bp_type，与 mpc 无关，
> 所以四个槽先各算一份，bp_reason 就只剩"按 bp_sel_r 选一个"这一级。
> 原来写的是 bp_type[bp_sel]（变量下标 = 一次 4:1 读）再比较，
> 那 2 级正好压在 mc_mpc 那条**只有半周期**的跨沿路径上。

### 原第 569–580 行

> DM 正在从 regf 取 dbg_state：把 regf 端口 A 的地址让给 dbg_idx。
> regf 换成双口 BSRAM 之后只剩两个物理读口，调试读口复用了 rd1 那一个
> （见 rtl-design/regf.v 顶部）。
> ⚠ 两个限定条件都是必须的，少一个就会**静默改坏正在跑的程序**：
> * `dbg_idx[7:4] == 0` —— 只有 0x00-0x0F 是寄存器。0x10-0x1F 是
> PC/mpc/指令字…（cpu_2bus_ver.v 的 dbg_val case），根本不碰 regf，
> 所以 doc §3.4 那个"跑着采样 PC"的用途不受影响。
> * `rm == RM_STOP` —— 运行中抢端口 A 会让 rd1 变成 regs[dbg_idx]，
> CPU 若正好在这一拍锁存 ALU 操作数就拿到错值。
> 于是"运行中读通用寄存器"这条路被关掉了，OP_RREG / OP_REGDMP 会在
> 译码处直接回 ST_NOT_HALT —— 见下面两处。旧代码靠第三个专用读口
> 才支持它，双口 BSRAM 没有第三个口。

### 原第 602–605 行

> 只在"等帧"时收整帧（发响应/做总线事务期间到达的字节丢掉 —— 停等流控）。
> ⚠ **刻意不看 rm**：运行期间也要能收命令，否则"停下来"这件事本身就没法
> 用命令表达（曾想过"运行期间任何字节都当中断"，但那样主机的 HALT 帧
> 第 2 个字节就会被当成帧首，直接失步）。Ctrl-C 改走明确的 OP_ABORT。

### 原第 617–624 行

> 异步事件帧的"链路空闲"闸门
> 为什么需要它：发响应期间到达的字节是要丢的（停等流控）。如果事件帧
> 和主机刚发出的命令帧撞在一起，命令帧的前几个字节会被丢掉 → 主机超时重传。
> 命令都是幂等的，重传能自愈；但对"运行到断点"这类不幂等的命令就难受了。
> 所以加一道闸：**只在 DM 连续空闲 ≥ 约 1.6 个字节时间**时才发事件帧。
> 主机在提示符下等断点时链路本来就是长时间空闲的，于是事件照样即时；
> 而主机正在发命令时一定不空闲，事件自动让路。
> （主机同时也轮询 STAT，信息不会丢 —— 见 doc §2.3。）

### 原第 674–678 行

> 上电状态：默认**跑起来**。这是"上电就跑缺省镜像"那条行为的来源，
> 也是 dbg-tb 里"还没 HALT 时总线命令回 NOT_HALT"的判据。
> 要"上电停着、等调试器发话"就综合时加 `-D DBG_BOOT_HALT`
> （tops/dbg/Makefile 里写了用法）。上电状态是**综合期**行为，
> 运行期没有别的办法能改。

### 原第 773–791 行

> ② 断点 / watchpoint 命中
>
> ⚠ 这里**拆成两拍**（2026-10-09）。这一拍只做两件事：
> 1) **控制动作**（rm/evt/hit_*/wp_armed）—— 它只依赖 bp_any，
> 离 mc_mpc 只有 ~5 级；
> 2) 把"命中的是哪个槽"**锁**下来。
> 而 stop_reason / stop_code / bp_hit_mask 要走
> bp_sel -> bp_type[] -> bp_reason 那一套，全部留到下一拍
> （见下面 `if (bp_snap)`）。
>
> 为什么要拆：mc_mpc 是 **negedge** 寄存器，从它出发到 posedge
> 触发器的路径只有**半个周期**预算。拆之前这条链是 12 级
> （bp 锥 8 级 + 状态机 case/if 折进 D 的 4 级），
> 在 60MHz 下等于要 8.33ns；拆之后跨沿只剩到 bp_any / bp_sel_r，
> 剩下的 reason/code/mask 全变成 posedge->posedge 的整周期路径。
>
> 为什么晚一拍拿到的是**同一组值**：下一拍 rm 已经是 RM_STOP，
> CPU 的 ce 被拉低、mpc 冻住，所以 bp_sel/bp_match 也就冻住了；
> 何况这两个值是被显式锁进 bp_sel_r/bp_mask_r 的，与冻不冻无关。

### 原第 852–857 行

> 断点停机后的下一拍：抄观察字段
> 放在执行控制块**之后**，所以它覆盖上面任何一支对这几个字段的赋值。
> 代价只有 1 拍，而且**看不见**：这几个字段是纯观察量（进 status_word，
> 异步事件帧还要等 idle_cnt >= evt_idle_max 才组装，那是几十~几百拍）。
> 收益：mc_mpc -> ... -> bp_reason -> 状态机 case/if mux 那一整段
> 从"跨沿的半周期路径"变成"锁存后按整周期走"。

### 原第 918–922 行

> 调试控制台：把 pending 的那个字符取走（**读清**，非幂等）。
> data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}
> 同时清 con_idle：主机在看着（见文件头的控制台说明）。
> ⚠ 不碰总线，所以 CPU 跑着也能答 —— 这是它能给打印做反压的
> 前提（程序正卡在 dbg_putc 的等待循环里也能被服务）。

### 原第 946–949 行

> 0x00-0x0F 是通用寄存器，只能从 regf 端口 A 取；运行中抢
> 端口 A 会改坏 CPU 的操作数（见 dbg_rf_re 处）。所以读
> 寄存器必须停机 —— 与 OP_WREG 同一条规矩。
> 0x10-0x1F 是 PC/mpc/…，不碰 regf，跑着读不受影响。

### 原第 965–968 行

> 0x20-0x2F 是 **CSR 窗口，可写** —— 和 0x10-0x1F 那一窗
> （PC/mpc/... 只读、PC 要走 SETPC）不同：CSR 本来就是
> 软件能写的东西，调试器只是换了个发起者。
> 目标 CSR 由 cpu 按 dbg_idx[3:0] 译码；不存在的号写不动。

### 原第 1007–1010 行

> 两条来路：addr0=0 的立即停机，或请求了同步停机但 CPU
> **已经在边界上**（debug_stop && pc_bnd）→ 后者语义上
> 等价于"同步停机立刻完成"，照 P_WSTOP 的格式回报原因；
> 只有 addr0=0 才按旧契约回 0。

### 原第 1290–1293 行

> 写脉冲在这一拍发出去。写口和读口共用 BSRAM 的端口 A，而
> WRITE_MODE=0（no_change）回读出来的是**写之前**的旧值，
> 所以要么再等一拍（P_WRR / P_WRR2），要么读到旧值。
> （原先这里直接 `resp_data <= dbg_state`，表现是 WREG 回读恒 0。）

### 原第 1507–1514 行

> 调试控制台：捞字符（P3.5）
> 放在 case **之后**：这样"同拍既被 CON 取走、又来了新字符"时，
> 新字符留下（非阻塞赋值后面那条赢）。否则会丢一个字符。
>
> ⚠ 必须认**上升沿**：csr_we 是微码控制字的一拍。主机若恰好在这一拍
> HALT，`ce` 冻住后 csr_we 保持高电平，恢复时那个微码字会被再执行
> 一次；不用边沿捕获就会把同一个字符发两遍（与 doc §7.4 的
> "在途事务重放"是同一类问题）。

## `tops/dbg/dbg_host.py`

### 原第 195–198 行

> 内存窗口上界（不含）。⚠ 这只是**内存**那一块的上界，**不是** DM 能访问的
> 上界 —— DM 现在内存和 MMIO 一视同仁，能不能访问由北桥的译码表当场决定。
> 这个常量留着是给"程序镜像必须落在 RAM 里"这类**语义上属于内存**的判断用的。
> 2026-10-17：data1-4 由 4K 加深到 8K，RAM 变成 0x0000-0xBFFF（48K）。

### 原第 227–236 行

> 从 BL616 控制台切回 UART 透传：敲 `choose uart`。
>
> ⚠ **不是** "Ctrl+X Ctrl+C 回车"。板上实测（2026-09-30，Tang Nano 20K）：
> * 进控制台：0x18 / 0x03 / 0x0d 要**分三次写、中间留 ~0.15s**；
> 一次 write 把三个字节连在一起发，进不去。
> * 出控制台：真正起作用的是 `choose uart` —— 它把 BL616<->FPGA 的链路模式
> 设回 uart，提示符随之消失。只发 Ctrl+X Ctrl+C 回车是**出不来**的
> （shell 把 ^C 当普通字符回显，然后继续待在控制台）。
> 这个问题第一次排查时被误导过：当时先发了 `choose uart`、紧接着发
> Ctrl+X Ctrl+C，于是误以为后者是钥匙。以本文件的实测结论为准。

### 原第 764–772 行

> [4] RAM 字节读写自检
> 挑一个镜像之外的地址，先把原值存下来，测完还回去。
>
> ⚠ scratch 必须落在 [0, RAM_LIMIT) 内，而且 scratch+8（本函数用到的最大的
> 偏移）也不能越界 —— 也就是 scratch <= 0xBFF7（RAM_LIMIT = 0xC000）。
> 历史：原先写的是 0x8000，正好**等于**当时的 RAM_LIMIT（[0x0000, 0x7FFF]），
> 被判 BAD_ADDR，和下面"越界 SB -> BAD_ADDR"那条自检互相矛盾，于是挪到
> 0x7FF0。2026-10-17 data1-4 加深到 8K 后 0x7FF0 落在 **data2**（0x6000-0x7FFF）
> 里，仍然有效；镜像只用到 0x0000 起步的几十字节，不冲突。

### 原第 818–822 行

> [5]~[8] 分时换程序：每支都下载一次，各跑 N 秒
> 每支的序列：HALT -> BURST_W 流式下载 -> 逐字节回读校验 -> RESET -> 跑 N 秒。
> 程序之间还会做一次逐字节 diff 打出来 —— blink_2x.s 与 gpio_blink.s 应该
> 只差 2 个字节（偏移 10/30 的延时立即数），这就是"LED 节奏的变化只来自
> 那一笔下载"的依据。

### 原第 853–856 行

> [6] 逐字节回读比对
> ⚠ 这一步是**逐字节**走 lb，一字节一个来回；上万字节的镜像要几十秒，
> 是日常迭代里最慢的一段。--no-verify 跳过它（BURST_W 的 count/sum16
> 还在，足够挡住绝大多数下载错误）。

## `tops/dbg/myrisc32-none-abi-dbg.py`

### 原第 159–164 行

> MMIO 提示
> ⚠ 这张表**只用于打印提醒**，**不参与任何"能不能访问"的判断** —— 判权自始至终
> 在北桥的译码表（DM 回 BAD_ADDR / OWN）。所以它跟 RTL 漂移的最坏后果是"提示
> 写得不准"，不会造成功能错误。正因为如此才敢在这里放一份：没有它，"确认要写
> 吗"只是一句空话，用户根本不知道自己在写什么。
> 刻意写得粗（只到"设备 + 需要注意的那个寄存器"），不逐位解释 —— 越细越容易漂。

### 原第 235–239 行

> 串口是**一条共享链路**：后台控制台线程的每笔 0x04 CON 不能和主线程的
> 命令帧交错（BURST_W 是"请求+载荷一口气写"，插进去就废了）。这把锁把
> "一笔完整事务"框住：线程只拿它做一次 CON 查询，主线程拿它跑整条命令
> —— 长命令（`c wait` / 阻塞式 `con`）期间线程自然让路，那两种场合本来
> 就由命令自己刷控制台。

### 原第 396–399 行

> 行尾 `\r` / `\n` 都算，而且**成对的 CRLF / LFCR 要一起吃掉**。
> 只看 `\n` 会出事：程序若按 `"\n\r"`（先 LF 后 CR）发，
> 拆走 `\n` 后剩一个孤零零的 `\r`，100ms 后当成残行补一个换行
> —— 屏幕上就多一个空行（实测踩到）。

### 原第 436–445 行

> MMIO **不进缓存、也不从缓存取**。两个理由：
> 1) 同一个寄存器在它的**字节偏移上是别名**的 —— 读 0xFFFF_F801 和读
> 0xFFFF_F800 拿到的是同一个 8 位 ODR。所以"写一个字节只失效那一个
> 地址"根本不够，别的偏移会留旧值。
> （实测踩过：写 ODR=0 之后 `d m 0xFFFF_F800 4` 回 `00 0f 0f 0f`，
> 后三个 0f 就是上一条 d m 的残留；新进程里同一读是 00 00 00 00。）
> 2) 更根本的是 MMIO **本来就不可重复读**：状态位自己会变（uart 的
> rx_req、IDR 反映引脚电平、中断挂起位），有些读还有副作用
> （uart DATA 会弹 RX FIFO）。缓存等于把一份陈旧快照当现状给用户。
> RAM 照旧缓存 —— 那才是真正可重复读的。

### 原第 452–455 行

> 快路：整段都在 RAM 里、缺口又够大时，一条流式读拿回来。
> ⚠ 只对**内存**开这条路。MMIO 不可重复读、还有副作用，绝不能被流式抓走
> （`cacheable()` 已经把 MMIO 排除了，这里再加一条上界判断做双保险）。
> 实测意义很大：16K 镜像的逐字节回读从 ~24s 降到 ~1s。

### 原第 729–739 行

> ⚠ 用**唯一**临时路径，并且**必须取 build_program 的返回值**。
>
> build_program() 对 .hex/.mem 输入是"原样当镜像用"——直接 return src，
> **不会往 out_hex 里写任何东西**。（dbg_host.py 自己是
> `hex_path = build_program(src, out)` 再用返回值的，它没这个问题。）
>
> 忽略返回值就会去读一个固定路径的旧文件，现象极其难查：
> 下载"成功"、count 和 sum16 全对上、逐字节回读也全等 —— 因为板上下载的
> 和拿来比对的基准都是那份陈旧镜像。校验链路完好，错的是"要下载什么"。
> 实测踩过：`l build/gpio_blink.hex`（44 字节 / sum16 0x0C21）实际下载了
> 上一次 load 留下的 led_flow（64 字节 / sum16 0x0F42）。

### 原第 1232–1241 行

> ⚠ readline 默认把 '/' 也算词边界（实测 delims =
> ' \t\n`~!@#$%^&*()-=+[{]}\\|;:\'",<>/?'，斜杠确实在里面）。
> 不改的话，在 `l build/` 上按 Tab，它交给补全器的 text 只有斜杠
> **后面**那截（这里是空串），于是 glob('*') 变成列当前目录 ——
> 现象就是"Tab 完全无视我敲的路径"。
>
> 而且这**不能**靠在补全器里自己重算词首来绕：readline 会拿它自己
> 的 begidx/endidx 去替换文本，我返回的 `build/gpio_blink.hex`
> 会被插到斜杠**后面**，变成 `l build/build/gpio_blink.hex`。
> 必须让它的词边界和我的一致，所以这里从 delims 里拿掉 '/'。

### 原第 1263–1268 行

> 候选列表只打**文件名**，不打目录前缀（对齐 bash / gdb 的观感）。
>
> readline 默认把补全器返回的字符串**原样回显**，所以 `l /tmp/<Tab><Tab>`
> 会打成 /tmp/a.vvp、/tmp/b.vvp ……；而 bash 打的是 a.vvp、b.vvp。
> 差别只在**显示**上 —— 返回给 readline 用于插入的必须仍是带路径的完整串，
> 否则补完变成 `l a.vvp`，命令直接错。所以这里用显示钩子单独排版。

## `tops/dbg/pico_dbg_top.v`

### 原第 1–57 行

> Tang Nano 20K 板级顶层 —— 带硬件调试模块（DM）的 CPU
>
> 与 tops/blinky/pico_top.v 只有三处差别：
> 1. 多引出两条调试串口的线（dbg_rx / dbg_tx），接板载调试器的 UART 通道；
> 2. rst 用 pin 88 —— blinky 那份写的 87 是错的（tops/uart-test/uart_test.cst
> 顶部有记录：用 87 时外壳会被反复复位）；
> 3. 把 dbg_reload 按实际 CPU 时钟算好传进去。
>
> clk     = pin 4    27 MHz 晶振
> rst     = pin 88   KEY，板上有下拉，按下为高
> dbg_rx  = pin 70   调试器 -> FPGA（已由 tops/uart-mem 实测连通）
> dbg_tx  = pin 69   FPGA -> 调试器（同上）
> gpio[7:0]= 8 位准双向口（引脚见 dbg.cst）。CPU 写 0xFFFF_F800 的 ODR、
> 读 0xFFFF_F804 的 IDR：写 0 = 强拉低，写 1 = 释放 + 弱上拉
> （板载 LED 是低电平点亮，但本板卡的 gpio 已经全部改到排针上）
> uart1_rx= pin 74   片上 usart RX（只有 -D USE_USART 才真的编进去）
> uart1_tx= pin 73   片上 usart TX（不定义 USE_USART 时恒为 1 = 空闲高）
> （没有 mclk 这种时钟测试点了：不需要为它占一个管脚。）
>
> 时钟：**默认直连 pin4 的 27MHz**（与 tops/blinky/pico_top.v 一致），
> dbg_reload = 233（27MHz 下 115200）。
>
> ⚠ 时序账（nextpnr 在 27MHz 直连下的实测）：
> Max frequency for clock     'cpu_clk' : 64.23 MHz
> Max frequency for clock 'soc.cpu_clk' : 21.43 MHz   <- 瓶颈
> 即 CPU 那个域按时序分析只有 21.43MHz，**27MHz 是超预算的**；但板上实测
> 功能正常（DM 可用、下载/运行程序都对）。模型偏保守的原因：soc.cpu_clk 是
> soc_v2.v 里 `clk | dbg_stop` 的**门控时钟**，在 nextpnr 里成了一个独立
> 时钟域，还要和 cpu_clk 做跨域分析。
>
> ✅ 已修：那个门控结果现在**推上全局时钟网**（`-D BUFG_CLK`，见 soc_v2.v）。
> 起因是那一步 PnR 直接**出不了比特流**：
> ERROR: Hold/min time violation for clock 'posedge soc.cpu_clk'
> clk-skew -1.96  Net soc.cpu_clk (41,16) -> (29,31)
> （打穿 soc.cu.data_temp[1].CE，总计 -0.32ns）
> 根因是 `clk | dbg_stop` 只是**一个或门的输出**，布线器把它当普通信号布，
> 跨列偏斜 ~2ns。和下面 CLK_DIV2 那条路踩的是**同一个坑**（那里 -0.85ns）。
> 加 BUFG 之后偏斜降到全局网量级，而且"第二个时钟域"也一起消失，
> fmax 数字才是真的。
> （另一条更彻底的路是把门控换成**时钟使能**，但设计文档 §3.1 明确否过：
> 要在每个时序模块里逐个门住写使能，漏一个就是"半冻结"。没走那条。）
>
> 要 13.5MHz 就加 `make user_flags="-D CLK_DIV2"`（dbg_reload 会自动跟着换）。
> ⚠ 但那条路（fabric DFF 分频 + BUFG）**在板上实测不出时钟**：PnR 通过、
> 比特流也出来了，可 LED 常亮不闪、调试串口零回音；同一批引脚换成 27MHz
> 直连就一切正常，所以问题确认在派生时钟这条路上。留着只作对照，
> 真要 13.5MHz 请改用 rPLL（见 /home/user/srcs/fpga-learn/mysrcs/my-ta20k-rpll）。
>
> 上板怎么用（DM 在 soc_v2 里由 `ifdef DBG` 打开，本板卡的 Makefile 固定开）：
> 1. 主机发 HALT  -> CPU 时钟被钳住，状态保留
> 2. 主机发 BURST_W 把程序 hex 流式写进 RAM
> 3. 主机发 RESET  -> CPU 从 PC=0 跑刚下载的镜像
> 于是"改程序 → 重跑"不再需要重综合 + 烧板。
>
> 注意：下面那条 `$readmemh("/tmp/main.hex")` 仍然在，它是**上电缺省镜像**
> （prog 指定的 hex 在综合前被拷到 /tmp/main.hex）。留着它，板子单独上电
> 还能跑旧程序；下载只是把 RAM 覆盖掉，出问题可以一键退回老流程。

### 原第 69–74 行

> GPIO 的第二口 P1（同一 GPIO 设备的 +0x08 ODR / +0x0C IDR）：
> P1[0]=pin83 SDIO_CLK / P1[1]=pin82 SDIO_CMD / P1[2]=pin84 SDIO_D0
> P1[3]=pin81 SDIO_D3  / P1[4]=pin85 SDIO_D1  / P1[5]=pin80 SDIO_D2
> P1[6]=pin30 / P1[7]=pin31（引到排针）
> 即 P1[3:0] 正好是一整套 SPI（SCK/MOSI/MISO/CS），P1[5:4] 是 SPI 模式
> 不用、但要保持高的 D1/D2。详见 tops/dbg/dbg.cst 与 devices/sd-spi/sd_pins.h。

### 原第 78–81 行

> 片上 SDRAM（Tang Nano 20K = GW2AR：SDRAM die 与 FPGA die 同封装）
> 端口名与参考工程 sdram-32b-ctrl 一致 ⇒ 那份 cst 里的 55 行 **SIP 键合脚**
> 可以整段照贴（换行位置都不用动）。见 doc/sdram-integration.md §5/§6。
> ⚠ SDRAM_CLK 由 soc_v2 内部的 clk 取反生成，不是这里送进去的。

### 原第 95–110 行

> 非默认：二分频 -> 13.5MHz。⚠ 这条路实测在板上不出时钟，只作对照
>
> 历史：直接拿 fabric 里一个触发器的输出当全芯片时钟（`clk_div <= ~clk_div`
> 然后 `wire cpu_clk = clk_div`），布线器会把它当**普通信号**布，跨列偏斜
> 实测可达 0.85ns。这个偏斜打穿了 rst_cnt 这种相邻位计数器的 hold 检查：
> 那次 PnR 报了 2 个 hold 违例，`clk-skew -0.85ns`，而数据通路本身有
> +0.77ns 正裕量 —— 即**逻辑完全够用，坏的是时钟**。
> （hold 违例与频率无关，是竞争条件，所以**不能靠降频绕过**，只能修时钟。）
>
> 后来改成过 BUFG，PnR 确实过了、比特流也出来了，但板上 LED 常亮不闪、
> 调试串口零回音 —— 整块 cpu_clk 域冻住。同一批引脚用 27MHz 直连一切正常，
> 所以问题确认在"派生时钟"这条路上，不在引脚、也不在复位。
> 要 13.5MHz 请改用 rPLL，别再走这里。
>
> 综合时 BUFG 由 yosys 的 Gowin 原语库提供；iverilog 没有那个库，
> 仿真替身在 rtl-design/sim_cells.v（用 `__ICARUS__` 包着，对综合透明）。

