.PHONY: build run synth pnr pack board_run all bit check board_check \
        just_run flash board_clean clean clean-vvp \
        cputb-remote test_intr commit test_hscb_ram build_asm test_c_language \
        usart_ctrl_tb full_c_compile fifo vpi cputb-dbgr-v2-vpi \
        cputb-dbgr-v2-vpi-run usart1_tty_use

# 仓库根相对当前 Makefile 的位置。
# 板卡目录（如 tops/blinky/）在 include 本文件之前把它覆盖为 ../..，
# 下方所有源文件路径即自动重定位。
ROOT ?= .

# ==== 源文件清单 ====
# 显式列出，不用 wildcard：wildcard 会把 devices/**/*-tb.v 之类的测试台
# 一起扫进来，而它们与主测试台重名（module tb），导致 module 重复声明。
# RTL 源文件目录（mctrl_signal_bitmap_v2.vh 等 include 文件也在这里）
RTL_DIR = $(ROOT)/rtl-design

alu_srcs = alu.v div32.v mul32.v
mem_srcs = handshake_bus_ram_64K.v virt_sram.v

# 公共 RTL：综合与仿真共用；不含板级顶层，也不含 testbench
rtl_srcs = \
  $(RTL_DIR)/instruction_decoder.v $(RTL_DIR)/pcptr.v $(RTL_DIR)/cpu_2bus_ver.v \
  $(RTL_DIR)/instr_reg.v $(RTL_DIR)/regf.v $(RTL_DIR)/mcode_ctrl_v2.v $(RTL_DIR)/soc.v \
  $(RTL_DIR)/intr_ctrl.v $(RTL_DIR)/north_bridge.v \
  $(ROOT)/devices/usart/fifo_32B.v $(ROOT)/devices/usart/usart-controller.v \
  $(ROOT)/devices/usart/usart-rx.v $(ROOT)/devices/usart/usart-tx.v \
  $(addprefix $(RTL_DIR)/,$(alu_srcs)) $(addprefix $(RTL_DIR)/,$(mem_srcs))

# 仅仿真使用的设备模型（虚拟终端，被 tbs/debugger-v2/tb.v 等实例化）
sim_dev_files = virt-term-rx.v virt-term-tx.v virt-term.v
sim_dev_srcs  = $(addprefix $(ROOT)/devices/virt-usart-term/,$(sim_dev_files))

# 仿真用源文件；板级构建用 $(rtl_srcs) + 板级顶层（见文件末尾）
srcs = $(rtl_srcs) $(sim_dev_srcs)

# `include 文件（mctrl_signal_bitmap_v2.vh）在 $(RTL_DIR) 下，
# iverilog 不按「包含文件所在目录」查找，必须显式给 -I
rtl_inc = -I $(RTL_DIR)

asm_src ?= data/test-instr/example.asm

cputb = "/tmp/a.out"
append_flags=""
flags = -s cputb -D test $(append_flags) -o $(cputb)

base_tb ?= $(ROOT)/tbs/cputb.v

build:
	iverilog $(rtl_inc) $(srcs) $(base_tb) $(flags)
run:
	$(cputb)

# 远程调试测试平台（文件 IPC，配合 debug_cli.py 使用）
cputb-remote:
	iverilog $(rtl_inc) -g 2012 -s cputb_remote -o /tmp/a_remote.vvp \
	$(srcs) tbs/cputb-remote.v
	@echo "编译成功：/tmp/a_remote.vvp"
	@echo "运行：vvp /tmp/a_remote.vvp"

test_intr:
	iverilog $(rtl_inc) $(srcs) tbs/cputb-exti.v \
	-s cputb_exti -D test -D usart1_tty_rx -o "/tmp/a.out"

commit:
	git add .
	git commit -m "$(shell date)"
test_hscb_ram:
	iverilog handshake_bus_cache_ram.v tbs/hsbc_ram_tb.v -o /tmp/tb
	/tmp/tb

build_asm:
	./tools/assembler/bin/parser_test -i $(asm_src) \
	-o data/ram_init.hex -f hex

main_src ?= /tmp/main.c

test_c_language:
	./tools/tcc-src/myrisc32-none-abi-tcc -S $(main_src) \
	-I ./tools/tcc-src/include/ -o /tmp/main.asm
	./tools/assembler/bin/myrisc32-none-abi-as -i /tmp/main.asm \
	 -o /tmp/main.hex -f hex 
	cp /tmp/main.hex ./data/ram_init.hex
	$(cputb)

usart_ctrl_tb:
	iverilog tbs/usart-ctrl-tb.v devices/usart/usart-tx.v devices/usart/usart-rx.v devices/usart/usart-controller.v devices/usart/fifo_32B.v  -o /tmp/utb

# === C 编译全流程（cproc → qbe → as → disasm）===
# 用法：make full_c_compile main_src=path/to/file.c
CPROC = /home/user/srcs/cproc-qbe-cc/cproc/cproc
QBE   = /home/user/srcs/cproc-qbe-cc/qbe-1.2/qbe

ssa="/tmp/main.ssa"
asm="/tmp/main.asm"
dias="/tmp/main.dias.asm"
hex="/tmp/main.hex"

full_c_compile:
	@echo "=== 1/4 cproc : $(main_src) → $(ssa) ==="
	$(CPROC) -emit-qbe $(main_src) -o $(ssa)
	@echo ""
	@echo "=== 2/4 qbe : $(ssa) → $(asm) ==="
	$(QBE) -o $(asm) $(ssa)
	@echo ""
	@echo "=== 3/4 as : $(asm) → $(hex) ==="
	./tools/assembler/bin/myrisc32-none-abi-as \
		-i $(asm) \
		-o $(hex) -f hex
	@echo ""
	@echo "=== 4/4 disasm : $(hex) → $(dias) ==="
	./tools/assembler/bin/myrisc32-none-abi-as -d $(hex) \
		-o $(dias)
	@echo ""
	@echo " 完成：$(main_src) → $(hex)"
fifo:
	cd devices/virt-usart-term/ && rm in out -f && mkfifo in out

# 许可驱动调试测试平台（FIFO 输入 + $display 输出，配合 cat > fifo 使用）
# 注意：vvp 需从项目目录运行，否则 $readmemh 找不到 data/ 下的文件

vpi:
	iverilog-vpi devices/virt-usart-term/vpi_fifo.c
	cp vpi_fifo.vpi /tmp/
	rm vpi_fifo.*

fifos=/tmp/debugger.fifo /tmp/virt_term_in /tmp/virt_term_out
# VPI 非阻塞模式（推荐）—— 编译 + 运行一步到位
cputb-dbgr-v2-vpi:
	iverilog $(rtl_inc) -D test -g 2012 -s cputb_dbgr \
	-o /tmp/dbgr_v2.vvp $(srcs) tbs/debugger-v2/tb.v
	@echo "编译成功：/tmp/dbgr_v2.vvp"
	rm -f $(fifos)
	mkfifo $(fifos)
	@echo "运行 VPI 模式：cd $(CURDIR) && vvp -m $(VPI_OUT) /tmp/dbgr_v2.vvp"

cputb-dbgr-v2-vpi-run:
	cd $(CURDIR) && vvp -m /tmp/vpi_fifo.vpi \
	/tmp/dbgr_v2.vvp & cat >/tmp/debugger.fifo

usart1_tty_use:
	@echo "=== USART TTY (VPI 模式) ==="
	@echo "  CPU 输出 <- 屏幕: cat /tmp/virt_term_out"
	@echo "  键盘输入 -> CPU: cat > /tmp/virt_term_in"
	@echo "  Ctrl+C 退出"
	@echo "=============================="
	cat /tmp/virt_term_out & cat > /tmp/virt_term_in

# 清理残留 VVP 进程和 FIFO
clean-vvp:
	@pkill -9 -x vvp 2>/dev/null || true
	@rm -f /tmp/debugger.fifo /tmp/dbg_cmd.fifo /tmp/dbg_rsp.txt /tmp/cmd_bytes.txt /tmp/sim_v2.txt
	@echo "已清理 VVP 进程和临时文件"

# 清理
clean: clean-vvp board_clean
	rm -f /tmp/a.out /tmp/tb /tmp/addi_tb /tmp/dbgr_v2.vvp /tmp/a_remote.vvp *.vcd

# ============================================================
#  板级构建（Gowin / Tang Nano 20K）
#
#  板卡目录（如 tops/blinky/）只需在 include 本文件之前给出板级变量：
#
#      ROOT      := ../..
#      top_src   := pico_top.v
#      cst       := pico.cst
#      board_asm := gpio_blink.s
#      include $(ROOT)/Makefile
#
#  源文件清单、工具链与下方规则均由本文件提供；综合命令由板卡目录里的
#  syn.tcl 承载（根目录也有一份）。
#  注意：这些规则里的相对路径以「执行 make 的目录」为基准，
#        因此板卡 Makefile 约定在板卡目录内执行（cd tops/blinky && make）。
# ============================================================

# ---- 工具链 ----
synthesizer ?= yosys
pnr_tool    ?= nextpnr-himbaechel
packer      ?= gowin_pack
burner      ?= openFPGALoader
assembler   ?= $(ROOT)/tools/assembler/bin/myrisc32-none-abi-as

# ---- 器件 / 板卡 ----
DEVICE   ?= GW2AR-LV18QN88C8/I7
FAMILY   ?= GW2A-18C
BOARD    ?= tangnano20k
OSS_ENV  ?= /home/share/appimages/oss-cad-suite/environment

# ---- 中间产物目录 ----
# 按 cwd 解析：仓库根 -> ./build/，板卡目录（cd tops/blinky）-> tops/blinky/build/
BUILD_DIR ?= build

# ---- 板级文件（默认指向 tops/blinky，便于在仓库根直接 make bit）----
# 注意：变量名带 board_ 前缀，避免与上方 full_c_compile 段里的
#       asm / hex（C 编译流程的 /tmp 中间文件）重名。
top_src   ?= tops/blinky/pico_top.v
top       ?= $(basename $(notdir $(top_src)))
cst       ?= tops/blinky/pico.cst
board_asm ?= tops/blinky/gpio_blink.s
board_hex ?= $(BUILD_DIR)/$(notdir $(board_asm:.s=.hex))
prog      ?= $(board_hex)
extra_flags ?=

# 综合脚本：路径按「执行 make 的目录」解析，故根目录用根的那份 syn.tcl，
# 板卡目录（cd tops/blinky）自动用板卡那份同名文件，无需覆盖。
synth_tcl ?= syn.tcl

synth_file ?= $(BUILD_DIR)/pico_syn.json
pnr_file   ?= $(BUILD_DIR)/pico_pnr.json
bit_file   ?= $(BUILD_DIR)/pico.fs

board_srcs = $(rtl_srcs) $(top_src)

# ---- 规则 ----
all: $(bit_file)
bit: $(bit_file)

$(board_hex): $(board_asm)
	@mkdir -p $(BUILD_DIR)
	$(assembler) -i $(board_asm) -o $(board_hex) -f hex

$(synth_file): $(board_srcs) $(prog) $(synth_tcl)
	@mkdir -p $(BUILD_DIR)
	cp $(prog) /tmp/main.hex
	$(synthesizer) $(extra_flags) -s $(synth_tcl)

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

check board_check:
	iverilog $(extra_flags) -I $(RTL_DIR) -s $(top) -o /tmp/board_check.vvp $(board_srcs)
	@echo "elaborate OK -> /tmp/board_check.vvp"

just_run:
	bash -c "source $(OSS_ENV); $(burner) -b $(BOARD) $(bit_file)"

flash: $(bit_file)
	bash -c "source $(OSS_ENV); $(burner) -f -b $(BOARD) $(bit_file)"

board_clean:
	rm -rf $(BUILD_DIR)
