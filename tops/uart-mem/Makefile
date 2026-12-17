
ROOT := ../..
.DEFAULT_GOAL := sim

top_src := uart_mem_top.v
cst     := uart_mem.cst

rtl_srcs := uart_mem_core.v decd.v \
            $(ROOT)/devices/std-uart/uart_rx_std_impl.v \
            $(ROOT)/devices/std-uart/uart_tx_std_impl.v \
            $(ROOT)/legacy/handshake_bus_ram_64K.v \
            $(ROOT)/legacy/virt_sram.v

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
