# Tang Nano 20K 板级构建 —— 带硬件调试模块（DM）的 CPU
#
#   cd tops/dbg && make              综合+布局布线+打包 (产物默认在 /tmp)
#   make build_save=1                产物落到 build/ 留档（要烧写/复用比特流时用）
#   make just_run                    下载到 SRAM（掉电即失）
#   make flash                       烧到 Flash（掉电保留）
#   make check                       iverilog 语法/连接检查
#   make dbg-sim                     DM 的仿真自查（不需要板子，111 项检查）
#   make user_flags="-D CLK_DIV2"    CPU 时钟二分频到 13.5MHz（⚠ 实测板上不出时钟，仅作对照）
#   make user_flags="-D USE_USART"   带上片上 usart
#   make full                        全功能：**用户 UART + 乘除法 + 总线寄存器片**
#                                    + **上电缺省程序 = boot/ 的 TF 卡 bootloader**
#                                      （卡后端 = **SD 原生模式 4-bit**，41.2 KB/s）
#                                    （= user_flags="-D USE_MULDIV -D USE_USART -D BUS_PIPE"，
#                                      省得每次敲那串引号；`make full just_run` 也行）
#   make full mkboot_defs=           程序不变，卡后端换回 **SPI 模式**（只有 4.16 KB/s）
#   make full prog=<别的 hex>        换掉上电缺省程序（命令行给的 prog 永远优先）
#   make full bus_pipe_flag=         同上但**不带**总线寄存器片
#                                    （27MHz 直连、只要吞吐、不要时序余量时用）
#                                    ⚠ 构建日志**默认开**：yosys/nextpnr/gowin_pack 的
#                                      完整输出会同时写一份到
#                                      $(BUILD_DIR)/pico_dbg_build.log
#                                      （默认 /tmp/myrisc-build/dbg/，build_save=1 则在 build/）。
#                                      加 `log=0` 关掉。见根 Makefile 的「构建日志」一节。
#
#   make user_flags="-D DBG_BOOT_HALT"
#                                     **上电就让 CPU 停着**，等调试器发话。
#                                     默认是上电就跑 RAM 里的缺省镜像（下面有说明）。
#                                     ⚠ 是**综合期**行为 —— 上电状态没有运行期的做法能改。
#                                     ⚠ 带上它之后 `tbs/dbg-tb.v` 会挂：那支 tb 假定
#                                       "复位后 CPU 在跑"（它靠这个验 NOT_HALT）。
#                                       所以这个开关只给板子用，别拿它跑 dbg-sim。
#
# 默认时钟：pin4 的 27MHz **直连**（dbg_reload=233），与 tops/blinky 一致。
# ⚠ 那段"fmax 只有 21.43MHz、27MHz 是超预算"的账已经过期：门控时钟早换成
#   时钟使能，再加上总线寄存器片与北桥并行译码，fmax 在 2026-10-09 那一轮的
#   最后一次提交（cfb7cf8）上摸到过 **61.85MHz**。
#   ⚠ 61.85MHz 是这套 SoC **目前能摸到的上限，不是当前值**：它之后加的寄存器组
#     （32 组）/ CSR 指令 / 调试器 CSR 窗口把密度顶了上去。HEAD（2026-10-11，
#     /tmp/myrisc-build/dbg/pico_dbg_build.log）实测 **46.42MHz** —— 27MHz 下
#     余量 1.72x，而且 21.54ns 里有 15.67ns（**73%**）是布线、不是逻辑。
#   详见 pico_dbg_top.v 顶部与 `bus_pipe_flag` 那一段。
#
# 本板卡与 tops/blinky 的差异有四处：
#   1. 顶层 pico_dbg_top.v：多引出 dbg_rx/dbg_tx，rst 换成验证过的 88；
#   2. 约束 dbg.cst：新增 pin 70/69；
#   3. 固定打开 -D DBG（见下面的 extra_flags），并因此把 DM 的源文件
#      （tops/dbg/dbg.v；devices/std-uart/* 已在根 Makefile 的 rtl_srcs 里，不再重复）
#      并进源文件清单 —— 用 board_extra_srcs，必须在 include 之前给（递归变量）。
#   4. 产物名前缀换成 pico_dbg，免得和 blinky 的产物在 /tmp 下混在一起。
#
# 程序镜像：prog 指定的 hex 会在综合前拷到 /tmp/main.hex，作为**上电缺省镜像**
# （wide_ram.v 的 $readmemh("/tmp/main_words.hex")，需 -D RAM_INIT）。默认是
# `tops/dbg/prog/led_flow.s`（流水灯）—— 它往 0xFFFF_F800（偏移 -0x800）写 ODR[3:0]，
# 而 ODR[3:0] 被镜像到 led[3:0] = pin 15..18，所以上电就能看到 4 颗 LED 依次流动、
# 首尾相接，一眼看出跑没跑（见下面的 board_asm）。
# 注意：这里的镜像**不是**唯一的程序来源，日常迭代走主机下载（HALT → BURST_W → RESET），
# 下载只是把 RAM 覆盖掉。
#
# 源文件清单、工具链与 Gowin 规则都在仓库根 Makefile 里，本文件只描述板级差异。
# 相对路径以「执行 make 的目录」为基准，故须在本目录内执行。

ROOT := ../..
.DEFAULT_GOAL := bit

top_src := pico_dbg_top.v
cst     := dbg.cst
out_tag := pico_dbg

# 本板卡要 DM，所以把 dbg_srcs 并进来。
# 用递归变量（= 而不是 :=）：dbg_srcs 是在 include 进来的根 Makefile 里定义的，
# 立即展开会拿到空值。
board_extra_srcs = $(dbg_srcs)

# ⚠ 指**源码**，不是 `build/flow.hex` 那种落盘的产物：后者是 build/ 下的中间产物
#   （.gitignore 掉了），拿它当默认程序会踩"改了源码却跑旧二进制"的老坑。先前那份
#   flow.hex 与 led_flow.s 的汇编结果**逐字节相同**，所以换成源码不改变上电行为。
board_asm := $(ROOT)/tops/dbg/prog/led_flow.s

# -D DBG 固定加上；其它开关用 user_flags 传，**不要直接覆盖 extra_flags** ——
# 那样会把 -D DBG 冲掉，DM 会被整块裁掉，现象是"串口完全没反应"，很难查。
#
# P3：**不再有 `-D BUFG_CLK`**。停机机制已经从"掐时钟"换成"时钟使能"，
# soc_v2 里那句 `clk | dbg_stop` 整条撤掉，也就没有需要推全局网的门控时钟了。
# （历史：门控结果不推 BUFG 会让 nextpnr 直接报 hold 违约出不了比特流，
#   clk-skew -1.96ns。那条记录留在 doc/debug-system-design.md §7.3。）

# ── `make full`：用户 UART + 乘除法 + 总线寄存器片 ──────────────────────
# 必须在下面那行 `extra_flags :=` **之前**，因为它把 $(user_flags) 在这一刻
# 就拼死了。
#
# ⚠ 为什么按 MAKECMDGOALS 判、而不是写 target-specific 的 user_flags：
#   `:=` 是立即展开 —— 解析到 extra_flags 那行时 $(user_flags) 已经被替换成
#   当时的值；target-specific 变量要等执行 recipe 才生效，赶不上。
#   所以只能在解析期就把 user_flags 补上。这样 `make full`、
#   `make full just_run`、`make full build_save=1` 三种用法都成立
#   （target-specific 的写法只有第一种成立）。
#   `override` 是为了在有人同时给了 `user_flags=...` 时**追加**而不是被顶掉。
#
# ── 为什么 BUS_PIPE（总线寄存器片）进 full（2026-10-09）──────────────────
#   当时实测收益很大：它在「主机（CPU/DM/DMA）↔ 北桥主机口」之间插一级
#   **对称的整条事务缓冲**，把跨 4 个模块的组合锥切断。
#       fmax          39.73 -> 61.85 MHz   （+56%）
#       最长结构路径   27 -> 23 级（北桥前缀）、24 -> 12 级（perr 链）
#   ⚠ 61.85MHz 是 2026-10-09 那一轮**最后一次提交（cfb7cf8）**的实测，至今仍是
#     这套 SoC 摸到过的**上限** —— 它**不是 HEAD 的数字**。HEAD（2026-10-11）实测
#     46.42MHz：逻辑比当时还短（7.87 -> 5.87 ns），布线却长了（13.32 -> 15.67 ns）；
#     资源涨上去（LUT4 61% -> 66%）之后摆不开，赚的那点被长途走线吃了回去。
#     所以 BUS_PIPE 现在**还赚不赚值得再验一次**，单变量：
#         make full bus_pipe_flag=
#   61.85MHz 对应 27MHz 直连板上余量 2.29x（**那是上限**；**HEAD 实际是 1.72x**）。
#   这块板子历史上就吃过"分析只有 21.43MHz 却按 27MHz 在跑"的亏
#   （见 pico_dbg_top.v 的时钟账）。
#
#   ⚠ **代价必须一起记住**：每个总线事务 +1 拍（取指 / load / store / DMA 全中），
#     CPI 11.08 -> 12.08（+9%）。所以 **27MHz 直连下吞吐反而是降的**
#     （2.44 -> 2.24 MIPS）。寄存器片的盈亏平衡时钟是
#         27MHz × 12.08/11.08 = 29.4 MHz
#     也就是说这一条是要**与"上 rPLL 提频"配套兑现**的。
#   ⚠ 两种配置都必须能编（它是 `ifdef`），所以要留一个关掉的开关 —— 见下面的
#     `bus_pipe_flag`，用法与根 Makefile 的 `ram_init_flag` 一致。
#
# 关掉它（只跑 27MHz 且只要吞吐时）：
#     make full bus_pipe_flag=
bus_pipe_flag ?= -D BUS_PIPE

ifeq ($(filter full,$(MAKECMDGOALS)),full)
override user_flags += -D USE_MULDIV -D USE_USART $(bus_pipe_flag)
endif

# ── `make full` 的**上电缺省程序**：boot/ 的 TF 卡 bootloader（2026-10-17）────
# `make full` 出的比特流默认带的就是 boot/bootloader.c：上电先从**板载卡槽**
# 读 MAIN.EXE 搬到 0x4000、再跳过去执行（见 boot/README.md）。于是烧完就是
# "插卡即跑"，不必再手敲 `prog=boot/build/bootloader.hex` —— 那本来是 README §0
# 里"出厂形态"的手工步骤，现在它是 `make full` 的默认。
#
# ⚠ 只在 `full` 上生效：默认的 `make` / `make bit` 仍是 led_flow.s 流水灯
#   （"上电一眼看出跑没跑"的习惯不变）。判法与上面 user_flags 那段同源 —— 都
#   必须在 include 根 Makefile **之前**定下来：`$(synth_file): $(board_srcs) $(prog)`
#   的依赖列表是解析时就展开的，之后再改 prog 只改得到 recipe、改不到依赖。
#
# ⚠ 这里用 `:=` 定死，但**命令行给的 prog= 依然赢**（make 的规矩），
#   所以 `make full prog=...` 这种老用法照旧管用；mkboot_defs 同理。
mkboot_src  ?= $(ROOT)/boot/bootloader.c
mkboot_hex  ?= $(ROOT)/boot/build/bootloader.hex
# 卡后端**默认 = SD 原生模式 4-bit**（板上实测 41.2 KB/s，SPI 只有 4.16 KB/s）。
# ⚠ 注意这不是 mkboot.sh 自己的默认（那个是 SPI）—— 上板要的是快的那条，所以
#   这里显式给。要回到 SPI：`make full mkboot_defs=`
# ⚠ 换协议必须给卡**断电**（拔出来再插回去）：SPI 是单向门。开发期若下过 SPI 版
#   bootloader，切到这份默认镜像后要先把卡重新拔插一次，详见 boot/README.md §0b。
mkboot_defs ?= -D BOOT_SD_NATIVE
ifeq ($(filter full,$(MAKECMDGOALS)),full)
  prog := $(mkboot_hex)
endif

extra_flags := -D DBG $(user_flags)

include $(ROOT)/Makefile

# `make full` 落地到默认那条 bit 链（综合 -> 布线 -> 打包）。
# ⚠ `make full check` 会连综合一起做（full 依赖 bit）；只想语法检查请用
#   `make check user_flags="-D USE_MULDIV -D USE_USART"`。
.PHONY: full
full: bit

# ── 换开关要能触发重综合 ────────────────────────────────────────────────
# 根 Makefile 里的 `$(synth_file)` **只依赖源码**，不依赖 extra_flags。于是
# "先按默认综合过、再 make full" 会得到 `Nothing to be done for 'bit'` ——
# 跑的还是旧比特流，而现象是"开关好像没生效"，这种坑很难往这儿想。
#
# 做法：把 extra_flags 编成一个短标签（md5 前 8 位）当 stamp 的**文件名**。
#   · 开关变了   -> 算出的是另一个文件名 -> 那个 stamp 不存在 -> 建出来（比
#                   syn.json 新）-> 逼 syn.json 重做一次；
#   · 开关没变   -> stamp 一直在、也不算 out of date -> 不会平白重综合。
# 注意**不要**给 stamp 挂 FORCE：那会让它每次都被"重做"，于是 syn.json
# 每次都被判成过期（recipe 跑过 = make 认为目标更新了），就变成每次都重综合。
# stamp 放 BUILD_DIR 下，跟着 build_save 走（默认 /tmp，不入库）。
FLAG_TAG   := $(shell printf '%s' '$(extra_flags)' | md5sum | cut -c1-8)
FLAG_STAMP := $(BUILD_DIR)/.flags.$(FLAG_TAG)
$(FLAG_STAMP):
	@mkdir -p $(BUILD_DIR)
	@printf '%s\n' '$(extra_flags)' > $@
$(synth_file): $(FLAG_STAMP)

# ── `make full` 上电缺省程序的构建规则：boot/bootloader.c -> $(mkboot_hex) ────
# ⚠ 规则必须写在 include **之后**：`$(assembler)` / `$(QBE)` 是在根 Makefile 里
#   定义的，写在 include 之前，依赖列表会在解析时展开成空串 —— 工具改了不重编，
#   而且**静默**（根 Makefile 顶部「汇编器」一节记的就是这个坑）。
#
# ⚠ 指**源码** boot/bootloader.c，不是现成的 boot/build/bootloader.hex：后者是
#   中间产物（.gitignore 掉了），拿它当默认程序会踩"改了 .c 却跑旧二进制"的老坑。
#   这里让 make 自己从源码重出，并且把该管的依赖都挂上：
#     · devices/ 下的头文件 —— bootloader 是 C 编出来的，改 .h 会改二进制；
#     · crt0.s             —— 栈顶与入口就写在这里面；
#     · $(QBE)             —— myrisc32 后端是我们自己改的，qbe 二进制一变代码
#                             生成就可能变（cproc 是第三方、极少动，与根 Makefile
#                             的 full_c_compile 一致，不做依赖）。
#   少挂哪一条，症状都是"改了源码，刷进去的还是旧 bootloader"。
MKBOOT_SRCS := $(mkboot_src) $(ROOT)/boot/mkboot.sh \
  $(wildcard $(ROOT)/devices/sd-spi/*.h) $(wildcard $(ROOT)/devices/soft-spi/*.h) \
  $(wildcard $(ROOT)/devices/sd-native/*.h) \
  $(ROOT)/devices/std-uart/uart.h \
  $(ROOT)/devices/dbg-con/dbg_con.s \
  $(ROOT)/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s

# 做法：**每次都重编**（bootloader 是 C，秒级），但**只有字节变了才动 $(mkboot_hex)
# 的时间戳**（先出 $@.new，与旧文件 cmp 相同就丢掉）。于是：
#   · 程序/开关/工具链真变了 -> 时间戳更新 -> 逼综合，这正确；
#   · 什么都没变           -> 时间戳不动  -> 不重综合，也正确。
#
# 为什么不用上面 FLAG_STAMP 那套「按值换 stamp 文件名」：$(mkboot_hex) 的**路径不随
# mkboot_defs 变**，A 后端 -> B 后端 -> 再切回 A 时，A 的 stamp 一直是那个旧时间戳，
# make 会认为 hex 比它新而**不重编** —— 结果是拿到 B 的字节、却当成 A 在跑。
# 换成"重编 + cmp"就与时间戳的历史无关，任何来回切都成立。
.PHONY: FORCE
FORCE:
$(mkboot_hex): FORCE $(MKBOOT_SRCS) $(assembler) $(QBE)
	@mkdir -p $(dir $@)
	MKBOOT_DEFS='$(mkboot_defs)' bash $(ROOT)/boot/mkboot.sh $(mkboot_src) $@.new
	@if cmp -s $@.new $@; then rm -f $@.new; else mv $@.new $@; fi

