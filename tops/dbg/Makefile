# Tang Nano 20K 板级构建 —— 带硬件调试模块（DM）的 CPU
#
#   cd tops/dbg && make              综合+布局布线+打包 (产物默认在 /tmp)
#   make build_save=1                产物落到 build/ 留档（要烧写/复用比特流时用）
#   make just_run                    下载到 SRAM（掉电即失）
#   make flash                       烧到 Flash（掉电保留）
#   make check                       iverilog 语法/连接检查
#   make dbg-sim                     DM 的仿真自查（不需要板子，39 项检查）
#   make user_flags="-D CLK_DIV2"    CPU 时钟二分频到 13.5MHz（⚠ 实测板上不出时钟，仅作对照）
#   make user_flags="-D USE_USART"   带上片上 usart
#
# 默认时钟：pin4 的 27MHz **直连**（dbg_reload=233），与 tops/blinky 一致。
# ⚠ nextpnr 报 soc.cpu_clk 的 fmax 只有 21.43MHz（cpu_clk 是 64.23MHz），
#   即 27MHz 按时序分析是超预算的，但板上实测功能正常。根因是 soc_v2.v 里
#   `clk | dbg_stop` 那个**门控时钟**成了独立时钟域 —— 要更稳应换成时钟使能。
#   详见 pico_dbg_top.v 顶部。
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
# （wide_ram.v 的 $readmemh("/tmp/main_words.hex")，需 -D RAM_INIT）。默认复用 blinky 的
# gpio_blink.s —— 它往 0xFFFF_F800（偏移 -0x800）写 ODR 的 bit0，而 ODR[3:0] 被镜像到
# led[3:0] = pin 15..18，所以上电就能看到 LED0 在闪（另外三颗常亮），一眼看出跑没跑。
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

# -D DBG 固定加上；其它开关用 user_flags 传，**不要直接覆盖 extra_flags** ——
# 那样会把 -D DBG 冲掉，DM 会被整块裁掉，现象是"串口完全没反应"，很难查。
#
# -D BUFG_CLK：把 soc_v2 里 `clk | dbg_stop` 那个门控时钟**推上全局时钟网**。
#   ⚠ 必须加。不加的话门控结果就是个普通网络，跨列偏斜 ~2ns，PnR 会报
#   `Hold/min time violation for clock 'posedge soc.cpu_clk'` 而**出不了比特流**
#   （实测 clk-skew -1.96ns，打穿 soc.cu.data_temp[*].CE）。详见 soc_v2.v 那段注释。
#   BUFG 是厂商原语：综合由 synth_gowin 的原语库提供（board_srcs 里的
#   rtl-design/sim_cells.v 在仿真下给替身，那个替身是纯连线）。
#   只有本板卡需要它 —— 门控只在 -D DBG 时存在，tops/blinky 那条路 dbg_stop
#   是常量 0，`clk | 1'b0` 会被综合折掉。
user_flags  ?=
extra_flags := -D DBG -D BUFG_CLK $(user_flags)

board_asm := $(ROOT)/tops/blinky/gpio_blink.s

include $(ROOT)/Makefile
