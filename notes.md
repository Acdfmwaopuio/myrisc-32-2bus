# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `Makefile`

### 原第 40–46 行

> 调试子系统（DM 本体 + 它自己的 UART）自成一套，源文件放在 tops/dbg/ 下 ——
> 与 tops/uart-mem 把 uart_mem_core.v 放在本目录是同一个组织方式。
> 它只被 soc_v2.v 的 `ifdef DBG` 块例化，所以**不进 rtl_srcs**：默认板级构建
> （blinky）的源文件清单与加调试之前一字不差，也不必解析这两个文件。
> 需要 DBG 的地方（dbg-sim 目标、将来的 tops/dbg/Makefile）自己把它加进源文件列表。
> ⚠ 这里**不再**列 devices/std-uart/*.v：uart_dev.v 现在常驻 rtl_srcs（片上串口
> 也用它），再列一遍就会在源文件列表里出现两次。DBG 与片上串口共用那一份实现。

### 原第 49–54 行

> 板卡可选的额外源文件：板卡目录在 include **之前**用递归变量给
> （如 tops/dbg/Makefile 里的 `board_extra_srcs = $(dbg_srcs)`）。
> 之所以要这个变量、而不是让板卡 include 之后去改 rtl_srcs：
> $(synth_file): $(board_srcs) $(prog)
> 这个依赖列表在**解析时**就展开了，include 之后再改只会改到配方里的那一份，
> 改不到依赖（同一个坑 tops/uart-test/Makefile 顶部有详细说明）。

### 原第 68–79 行

> 汇编器
> bin/ 不进版本库（tools/assembler/.gitignore 里忽略），而且**汇编器源码的改动
> 会改变它接受的语言**：lexer.c 修过之后 "-0x800" 这种负十六进制字面量才可用，
> 而新内存图（doc/dma-design.md §3）的程序全靠这种写法。所以这里做两件事：
>
> 1. 在**所有规则之前**定义 assembler。make 的依赖列表是解析时就展开的，
> 定义写在规则后面的话，前面那些 `$(assembler)` 会展开成空串，
> 依赖静默丢失 —— 正是"改了 lexer.c 却仍用旧二进制"的根源。
> 2. 给出「源码 → 二进制」的规则，凡是用汇编器的目标都依赖它。
>
> 效果：`make dbg-sim` / 板级构建 / 各 autotest 脚本都会在需要时自动重编，
> 拿不到旧二进制，也就不可能拿到假失败。

### 原第 89–94 行

> 临时产物目录
> 仿真产物（.vvp / .vcd）一律写这里：/tmp 是 tmpfs 内存盘，不落盘、不磨损
> SSD。这些文件没有留存价值，堆在仓库里只会白白增加写入量。
> （full_c_compile 那条 C 编译流程的中间文件也是直接写 /tmp 的，本来就落不了
> 盘，所以没有改用它；main_src 是输入，同样保持用户的 /tmp/main.c 约定。）
> 综合产物的位置另见下方「中间产物目录」，那个受 build_save 控制。

### 原第 101–105 行

> 仿真构建要带 -D sim -D RAM_INIT：
> -D sim      宽 RAM 在 initial 里清零（等价旧 virt_sram 的 `ifdef test` 清零），
> 否则程序没写过的字读到 x，判据全废。
> -D RAM_INIT 宽 RAM 从 /tmp/main_words.hex 载入程序（等价旧 virt_sram 无条件
> 读 /tmp/main.hex）。注意那是**字**级 hex，所以下面先 hex2words 转一遍。

### 原第 140–146 行

> 中断控制器 intr_ctrl 单元测试：不跑 CPU，直接驱动它的 req_* 握手口。
> 只编译 intr_ctrl.v 一个文件，所以不依赖微码/汇编/总线。
> 结论行 "INTRCTRL RESULT: PASS/FAIL" 在 $(SIM_DIR)/intr_ctrl.log，退出码 0/1。
> 乘法器组件测试：**64 位积的两个半部分**分别统计。
> ISA 层面的 mulu/muliu 只取低 32 位，所以高半部分错了 run_muldiv.sh 抓不到；
> 而 alu.v 的 OP_MULH 取的就是高半部分。详见 test-instr/autotest/mul32_tb.v 文件头。
> 只编译 mul32.v 一个文件，不依赖微码/汇编/总线，任何目录都能跑。

### 原第 166–174 行

> 定时器/计数器单元测试（设备在 devices/timers/ 下，**不跑 CPU**）：
> timer_tb      —— 单通道 hsbus_timer（24 项：定时语义 + 计数器模式）
> timer_pair_tb —— 两通道共用一个总线口的 hsbus_timer_pair（12 项：通道隔离）
> timer_cpu     —— **CPU 级端到端**（跑整个 SoC + 微码 + 汇编器）：验 MMIO 地址
> （0xFFFF_EC00/+0x10）与 irq0/irq1 的接线，8 项
> 前两个只编译 devices/timers/ 下的文件，所以**不受 rtl_srcs 里任何改动影响**
> （rtl_srcs 坏了这两个目标照样能跑，反之亦然）；timer_cpu 走的是整机，会被
> rtl_srcs 影响。
> 结论行在 $(SIM_DIR)/<name>.log，退出码 0/1。

### 原第 201–206 行

> SDRAM 独立设备单元测试（**不跑 CPU**，只编译 devices/sdram/ 下的文件）。
> 被测：窗口层（字节地址/非对齐）→ 字级层（对齐字+字节使能）→ sdram_32b → 颗粒模型。
> 本目标只跑**正例**；完整回归（正例 + 6 个负例，负例证明测试不是空跑）在
> devices/sdram/run.sh，用 `bash devices/sdram/run.sh all` 跑：
> 负例靠 python 往 RTL 里注入错误再编译，不适合塞进 Makefile。
> ⚠ sdr_model.v 是**仿真专用**颗粒模型（内含 8MB 存储阵列），**不要**加进 rtl_srcs。

### 原第 245–249 行

> C 编译全流程（cproc → qbe → as → disasm）
> 用法：make full_c_compile main_src=path/to/file.c
>
> ⚠ 这里原来写的是绝对路径 /home/user/srcs/cproc-qbe-cc/...，那个目录**不存在**
> （工具链在仓库的 tools/ 下），所以这个目标一直是坏的。改成相对 $(ROOT)。

### 原第 252–257 行

> ⚠ 还有一个更容易踩的：qbe 的 myrisc32 后端源码在
> tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c，它的 crt0 里写死了栈顶。
> 新内存图（低 32K RAM）之后那里必须改成 `lui sp, 0x4`，而**源码改了必须重编
> qbe**（`make -C tools/cproc-qbe-cc/qbe-1.2`），否则程序用的还是旧二进制 →
> 栈落在 0x10000 那个未分配空洞里，现象是"能跑但一用栈就错"，极难查。

### 原第 288–294 行

> 硬件调试模块（dbg_top）的仿真自查
> 与 tops/uart-mem 同一套思路：引脚级 UART 主机模型 + 端到端
> （下载程序 -> 复位 -> CPU 真的按下载的镜像跑起来）。
> 镜像由汇编器现场生成到 $(SIM_DIR)（tmpfs），所以 gpio_blink.s 一改自动跟上。
> vvp 必须从仓库根跑：镜像用绝对路径，而 mcode_ctrl_v2 用的是 ./data/*.hex。
> 镜像路径在 tbs/dbg-tb.v 里是硬编码的 /tmp/dbg_program.hex
> （沿用旧 virt_sram 硬编码 /tmp/main.hex 的那套约定），所以这里不跟 $(SIM_DIR) 走。

### 原第 310–316 行

> 板级默认开关：总线寄存器片（-D BUS_PIPE）
> 与 `make -C tops/dbg full`（上板那条链）保持一致 —— **板级仿真要跑要上板的
> 那个配置**，否则测的和烧的是两个东西。
> ⚠ tops/dbg/Makefile 里也有一份同名 `?=`：它必须在 include 本文件**之前**就
> 定义好，才能进 `make full` 的 user_flags。两处值相同，谁先解析谁生效
> （tops/dbg 先解析，所以那份总是赢；这里这份只服务从仓库根直接 make 的用法）。
> 关掉：make dbg-sim bus_pipe_flag=

### 原第 326–332 行

> jal 返回地址回写的回归测试
> 仓库里所有程序都只用 `jal zero` 当跳转，所以这个 bug 一直测不出来；
> 这支程序（tops/dbg/prog/jal_call.s）真的做了函数调用与返回。
> 程序走 /tmp/main.hex 约定（旧 virt_sram 的路径约定保留），所以这里会覆盖那个文件
> （它是 tmpfs 里的中间产物，综合规则每次都会重新 cp 过去）。
> RAM_INIT 让 wide_ram 从 /tmp/main_words.hex（hex2words.py 转出来的字级 hex）
> 载入程序；-D sim 让它顺手把 RAM 清零，这样程序没写过的字不再是 x。

### 原第 352–355 行

> VPI 非阻塞模式（推荐）—— 编译 + 运行一步到位
> ⚠ 必须带 -D USE_USART：这个 tb 的 virt_term 直接层次引用 soc.uc1.baud_clk 取位时钟
> （SoC 不再为位时钟开端口），而 soc.uc1 只在 USE_USART 下存在。
> 不开这个宏，virt_term 的位时钟是常量，终端本来就是死的。

### 原第 386–395 行

> 板级构建（Gowin / Tang Nano 20K）
>
> 板卡目录（如 tops/blinky/）只需在 include 本文件之前给出板级变量：
>
> ROOT      := ../..
> top_src   := pico_top.v
> cst       := pico.cst
> board_asm := gpio_blink.s
> out_tag   := pico            # 产物名前缀，默认就是 pico

### 原第 397–403 行

> 源文件清单、工具链与下方规则均由本文件提供，综合命令也由本文件
> 拼好传给 yosys（没有单独的 syn.tcl，源文件清单只有一处）。
> 注意：这些规则里的相对路径以「执行 make 的目录」为基准，
> 因此板卡 Makefile 约定在板卡目录内执行（cd tops/blinky && make）。
> 综合产物默认进 /tmp，要留到硬盘上加 build_save=1（详见「中间产物目录」）。

### 原第 418–425 行

> 中间产物目录
> 综合 / 布局布线 / 打包的中间文件动辄几十到几百 MB，默认全部写到 /tmp
> （tmpfs 内存盘）：不落盘、不磨损 SSD，也不占仓库空间。
> make bit                  产物在 /tmp/myrisc-build/<板卡目录>/
> make bit build_save=1     产物落本目录下的 build/（与以前一致）
> 需要把比特流留到下次 make 复用、或者拿去烧写并留档时，才加 build_save=1。
> 注意 /tmp 掉电即失；另外下面按「执行 make 的目录」分一层子目录，免得在
> 仓库根 make 和进板卡目录 make 时互相覆盖。

### 原第 444–449 行

> 上电缺省镜像：`-D RAM_INIT` 让 wide_ram.v 在上电时把 /tmp/main_words.hex
> $readmemh 进 RAM，于是**一上电 CPU 就在跑那支程序**（tops/dbg 默认是
> gpio_blink.s，LED0 会闪）。
> 要"上电 RAM 是空的、CPU 没程序可跑"就 `make ram_init_flag=`（清空这个变量）。
> ⚠ 光清这个还不够 —— CPU 上电**仍然在跑**（只是跑一堆 0），
> 要连"跑"一起关掉见 tops/dbg/Makefile 的 `-D DBG_BOOT_HALT`。

### 原第 459–469 行

> 构建日志：默认把三个工具的**完整** stdout+stderr 同时送终端和 $(log_file)
> make bit          -> 一份干净的完整 log（synth 那段先截断，pnr/pack 追加）
> make bit log=0    -> 关掉，行为与加这段之前一字不差
> make bit build_save=1 -> 日志跟着产物落进 build/ 留档，否则在 /tmp 里（掉电即失）
>
> ⚠ 为什么不能简单写 `cmd | tee -a log`：recipe 用的是 /bin/sh（本机是 dash），
> 既没有 pipefail 也没有 PIPESTATUS，管道会让 make 拿到 **tee 的退出码 0** ——
> yosys/nextpnr 失败会被当成成功，然后拿着上一次的旧 json 继续往下走，
> 拿到一份看着像成功、实际是旧设计的结果。这是最坏的一种错。
> 所以下面只给这三个目标单独换成 bash+pipefail，**不动全局 SHELL** ——
> 仓库里还有几百条别的 recipe，global 改成 bash 会顺带改掉它们的 echo/转义行为。

### 原第 511–526 行

> ── 放置器每格的尝试次数上限（可选旋钮，默认不传）──────────────────────────
> ⚠ 参数是**除数 N**，不是次数。nextpnr -h 的原文：
> allow placer to attempt up to max(10000, total cells^2 / N)
> iterations to place a cell (int N, default: 8, 0 for no timeout)
> 所以 **N 越大尝试越少**：N=8 是默认值，N 小才更"耐心"，N=0 表示不设上限。
>
> 2026-10-18 踩过的坑（写在这里免得再犯）：`make full`（71% LUT）报
> "Unable to find legal placement for ... MUX2_LUT7 after 86638867 attempts"，
> 当时以为"放大约束超时"能救，传了 9e8 —— 实际上把 attempts 从默认的几千万
> 压到了下限 10000，方向反了。后来那两次能摆下，是因为综合配置换成了只带
> -D DBG 的 59% LUT 版本（.flags 变了），**不是这个参数的功劳**。全功能配置
> 那次失败是设计离放置器可行域太近，光加尝试次数救不了 —— 要降拥塞。
>
> 默认不传（= nextpnr 默认 N=8）。真要"再努力一点"：
> make pnr pnr_heap_timeout=1     # 尝试次数 = 默认的 8 倍
> make pnr pnr_heap_timeout=0     # 不设上限（可能非常久）

### 原第 540–545 行

> ⚠ gowin_pack 的 `-d` 要的是 **chipdb 家族名（$(FAMILY)），不是完整型号**。
> 传 `GW2AR-LV18QN88C8/I7` 时 apycula 的正则会把它化简成 `GW2A-18`（尾部字母
> 被 `[A-Z]*` 吃掉），于是加载**非 C 版**的 chipdb —— 那一版的 X0Y10（左侧
> SIP 焊盘，`IO_sdram_dq[2]` 正落在这儿）只有 IOBA、没有 IOBB，打包直接
> `KeyError: 'IOBB'`（2026-10-17 踩到）。参考工程 sdram-32b-ctrl 用的就是
> `-d $(FAMILY)`；nextpnr 那边本来用的也是 family ✓。

## `cleanup.sh`

### 原第 14–17 行

> 2. 杀掉仿真相关的 cat 进程
> cat > /tmp/debugger.fifo    (debugger-v2 命令输入)
> cat > devices/virt-usart-term/in   (USART 键盘输入)
> cat devices/virt-usart-term/out    (USART 输出显示)

