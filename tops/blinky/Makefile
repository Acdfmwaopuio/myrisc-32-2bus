# Tang Nano 20K blinky 板级构建（只引出一个 GPIO）
#
#   cd tops/blinky && make      综合+布局布线+打包 (产物默认在 /tmp)
#   make build_save=1           产物落到 build/ 留档（要烧写/复用比特流时用）
#   make just_run               下载到 SRAM（掉电即失）
#   make flash                  烧到 Flash（掉电保留）
#   make check                  iverilog 语法/连接检查
#   make extra_flags="-D USE_USART -D USE_MULDIV"   带上 usart 与乘除法
#
# 程序镜像：prog 指定的 hex 会在综合前拷到 /tmp/main.hex
# （wide_ram.v 用 $readmemh("/tmp/main_words.hex") 初始化片上存储器，需 -D RAM_INIT）
# 默认用 gpio_blink.s 汇编出来的 gpio_blink.hex；
# 想换程序：make prog=../../data/ram_init.hex
#
# 源文件清单、工具链与 Gowin 规则都在仓库根 Makefile 里，
# 本文件只描述板级差异（顶层、约束、程序镜像）。
# 相对路径以「执行 make 的目录」为基准，故须在本目录内执行。

ROOT := ../..
.DEFAULT_GOAL := bit

top_src   := pico_top.v
cst       := pico.cst
board_asm := gpio_blink.s

include $(ROOT)/Makefile
