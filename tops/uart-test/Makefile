# Tang Nano 20K —— devices/uart 上板验证外壳
#
#   cd tops/uart-test && make          综合+布局布线+打包 -> build/uart_test_top.fs
#   make just_run                      下载到 SRAM（掉电即失）
#   make flash                         烧到 Flash（掉电保留）
#   make sim                           仿真自查外壳(不需要板子) -> PASS/FAIL
#   make check                         iverilog 语法/连接检查
#   make test                          用 host_test.py 走串口测试
#   make extra_flags="-D CLK_13M5"     按 13.5 MHz 算波特率
#
# 为什么本文件自带规则、而不 include 根 Makefile
# ----------------------------------------------
#   根 Makefile 是 board_srcs = $(rtl_srcs) $(top_src), 而 rtl_srcs 里没有
#   devices/uart/。rtl_srcs 又是无条件赋值; 更麻烦的是
#       $(synth_file): $(board_srcs) $(prog)
#   这个依赖列表在**解析时**就展开了, 所以在 include 之后覆盖 board_srcs 只会
#   改到配方里的那一份、改不到依赖, 会留下"改了 uart-tx.v 却不重建"的坑。
#   与其在共享 Makefile 上开后门, 不如本目录自带规则, 边界清楚。
#
#   本设计只有两个源文件、且不例化 CPU, 所以根 Makefile 的 prog/main.hex
#   那一套也用不上。

ROOT := ../..

DEVICE  ?= GW2AR-LV18QN88C8/I7
FAMILY  ?= GW2A-18C
BOARD   ?= tangnano20k
OSS_ENV ?= /home/share/appimages/oss-cad-suite/environment

synthesizer ?= yosys
pnr_tool    ?= nextpnr-himbaechel
packer      ?= gowin_pack
burner      ?= openFPGALoader

top        := uart_test_top
top_src    := uart_test_top.v
cst        := uart_test.cst
uart_srcs  := $(ROOT)/devices/uart/uart-tx.v $(ROOT)/devices/uart/uart-rx.v
srcs       := $(top_src) $(uart_srcs)

extra_flags ?=

BUILD_DIR  := build
synth_file := $(BUILD_DIR)/$(top)_syn.json
pnr_file   := $(BUILD_DIR)/$(top)_pnr.json
bit_file   := $(BUILD_DIR)/$(top).fs

PORT   ?= /dev/ttyUSB1
PYTHON ?= python3

.DEFAULT_GOAL := bit
.PHONY: all bit synth pnr pack sim check just_run flash test clean

all: $(bit_file)
bit: $(bit_file)

# 必须在 tops/uart-test 目录内执行（相对路径以 cwd 为基准）
$(synth_file): $(srcs)
	@mkdir -p $(BUILD_DIR)
	$(synthesizer) $(extra_flags) -p "read_verilog $(srcs); \
	synth_gowin -family gw2a -top $(top) -json $(synth_file)"

$(pnr_file): $(synth_file) $(cst)
	@mkdir -p $(BUILD_DIR)
	$(pnr_tool) --json $(synth_file) --write $(pnr_file) \
		--device $(DEVICE) \
		--vopt family=$(FAMILY) \
		--vopt cst=$(cst)

$(bit_file): $(pnr_file)
	@mkdir -p $(BUILD_DIR)
	$(packer) -d $(DEVICE) -o $(bit_file) $(pnr_file)

synth: $(synth_file)
pnr:   $(pnr_file)
pack:  $(bit_file)

# 仿真自查: 给外壳配一个主机模型, 验 banner 与回显, 不需要板子
sim:
	iverilog -o /tmp/board_sim.vvp board_sim.v $(srcs)
	vvp /tmp/board_sim.vvp

# 语法/连接检查 (只做 elaborate, 不跑仿真)
check:
	iverilog -s $(top) -o /tmp/uart_test_check.vvp $(srcs)
	@echo "elaborate OK -> /tmp/uart_test_check.vvp"

just_run:
	bash -c "source $(OSS_ENV); $(burner) -b $(BOARD) $(bit_file)"

flash: $(bit_file)
	bash -c "source $(OSS_ENV); $(burner) -f -b $(BOARD) $(bit_file)"

test:
	$(PYTHON) host_test.py --port $(PORT)

clean:
	rm -rf $(BUILD_DIR)
