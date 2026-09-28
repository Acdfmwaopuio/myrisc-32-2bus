# Tang Nano 20K —— UART 控内存 原型 (字节读写) + 仿真自查
#
#   cd tops/uart-mem && make            仿真自查 -> PASS/FAIL (不需要板子)
#   cd tops/uart-mem && make check      只做 elaborate, 查语法/连接
#   cd tops/uart-mem && make bit        综合+布局布线+打包 (产物默认在 /tmp, 见下)
#   cd tops/uart-mem && make bit build_save=1   产物落到 build/ 留档
#   cd tops/uart-mem && make just_run   下载到 SRAM (掉电即失)
#   cd tops/uart-mem && make flash      烧到 Flash (掉电保留)
#   cd tops/uart-mem && make clean
#
# 源文件清单、工具链、Gowin 规则(bit/synth/pnr/pack/check/just_run/flash/clean)
# 都在仓库根 Makefile 里, 本文件只描述板级差异 —— 与 tops/blinky 同一套写法。
# 相对路径以「执行 make 的目录」为基准, 故须在本目录内执行。
#
# 与 tops/blinky 的差异只有四处:
#   1. rtl_srcs 整份换掉: 只要"本原型 + devices/uart/uart-tx + 内存", 不要 CPU。
#      根 Makefile 里 rtl_srcs 是可覆盖的(?=), 且在 include 之前赋值, 综合规则的
#      依赖列表(board_srcs)就会用上这一份 —— 不需要在本目录重复一遍综合配方。
#   2. prog: virt_sram.v 把镜像路径硬编码成 $readmemh("/tmp/main.hex"), 综合配方
#      会先把 $(prog) 拷过去。本原型不预置镜像(内容由 UART 写入), 指向任意一份
#      已存在的 hex 即可; 这样也顺带绕开了根 Makefile 里"汇编 gpio_blink.s"那步。
#   3. sim 是本目录独有的目标(根 Makefile 没有)。
#   4. 产物名字前缀: 根 Makefile 默认 pico(blinky 用的), 本原型换成 uart_mem_top。
#      目录不在这里写死 —— BUILD_DIR 由根 Makefile 按 build_save 决定:
#        默认 /tmp/myrisc-build/uart-mem/ (tmpfs, 不落盘)
#        build_save=1 -> 本目录 build/ (与以前一致)
#
# 注意: 根 Makefile 里写死了 all: $(bit_file), 所以 `make all` 是"出比特流";
#       默认目标由下面的 .DEFAULT_GOAL 改成 sim, `make` 无参数时跑仿真。

ROOT := ../..
.DEFAULT_GOAL := sim

top_src := uart_mem_top.v
cst     := uart_mem.cst

rtl_srcs := uart_mem_core.v decd.v \
            $(ROOT)/devices/std-uart/uart_rx_std_impl.v \
            $(ROOT)/devices/std-uart/uart_tx_std_impl.v \
            $(ROOT)/rtl-design/handshake_bus_ram_64K.v \
            $(ROOT)/rtl-design/virt_sram.v

prog := $(ROOT)/data/ram_init.hex

# 产物文件名前缀(根 Makefile 用它拼 synth/pnr/bit 三个名字), 目录由
# 根 Makefile 按 build_save 决定, 这里不要自己写 build/ —— 写死了就没法
# 改到 /tmp 去, 又会天天往硬盘上倒几百 MB 中间文件。
out_tag := uart_mem_top

include $(ROOT)/Makefile

# 仿真: -D test 让 virt_sram 先把 64KB 数组清零(本测试只做写->读回, 不依赖镜像)
sim:
	iverilog -D test -o $(SIM_DIR)/uart_mem_tb.vvp $(board_srcs) uart_mem_tb.v
	vvp $(SIM_DIR)/uart_mem_tb.vvp

.PHONY: sim
