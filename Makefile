.PHONY: build run synth pnr pack board_run all bit check board_check \
        just_run flash board_clean clean clean-vvp \
        cputb-remote test_intr commit test_hscb_ram build_asm test_c_language \
        usart_ctrl_tb full_c_compile fifo vpi cputb-dbgr-v2-vpi \
        cputb-dbgr-v2-vpi-run usart1_tty_use dbg-sim jal-tb intr_ctrl_tb mul32_tb \
        timer_tb timer_pair_tb timer_cpu sdram_tb hex2words

# 仓库根相对当前 Makefile 的位置。
# 板卡目录（如 tops/blinky/）在 include 本文件之前把它覆盖为 ../..，
# 下方所有源文件路径即自动重定位。
ROOT ?= .

# 源文件清单
# 只写文件名，目录前缀用 addprefix 统一加，避免逐文件重复前缀。
# 不用 wildcard：会把 *-tb.v 之类的测试台一起扫进来（与主测试台重名）。

# RTL 源文件目录（mctrl_signal_bitmap_v2.vh 等 include 文件也在这里）
RTL_DIR = $(ROOT)/rtl-design
DEVS = $(ROOT)/devices
# ⚠ 定义在 rtl_srcs **之前**：rtl_srcs 会出现在板级 Makefile 的依赖列表里，
#   那是解析时展开的（见文件里 board_srcs 那段注释），后定义会展开成空串。
TIMERS_DIR = $(DEVS)/timers
SDRAM_DIR  = $(DEVS)/sdram
# 公共 RTL：综合与仿真共用；不含板级顶层，也不含 testbench
# 板卡目录可在 include 之前用 `rtl_srcs := ...` 整份覆盖（如不例化 CPU 的
# 原型），下面 board_srcs 是递归变量，会跟着用上覆盖后的值。
rtl_srcs ?= \
  $(addprefix $(RTL_DIR)/, instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v \
    instr_prefetch.v rf_ram_2r1w.v regf.v mcode_ctrl_v2.v soc_v2.v intr_ctrl.v \
    irq_map.v \
    north_bridge_v2.v bus_ctrl_reg.v dma_ctrl.v alu.v div32.v mul32.v wide_ram.v \
    ram_win_adapter.v bus_reg_slice.v) \
  $(addprefix $(DEVS)/std-uart/, uart_rx_std_impl.v uart_tx_std_impl.v uart_dev.v) \
  $(addprefix $(DEVS)/fifo/, fifo_ctrl.v dual_port_mem.v) \
  $(addprefix $(DEVS)/, gpio_reg.v) \
  $(addprefix $(TIMERS_DIR)/, hsbus_timer.v hsbus_timer_pair.v) \
  $(addprefix $(SDRAM_DIR)/, sdram_32b.v hsb_sdram.v hsb_sdram_cfg.v \
    hsb_sdram_win.v sdram_dev.v) \

dbg_srcs = $(ROOT)/tops/dbg/dbg.v

board_extra_srcs ?=

# 仅仿真使用的设备模型（虚拟终端，被 tbs/debugger-v2/tb.v 等实例化）
sim_dev_srcs = \
  $(addprefix $(ROOT)/devices/virt-usart-term/,virt-term-rx.v virt-term-tx.v virt-term.v)

# 仿真用源文件；板级构建用 $(rtl_srcs) + 板级顶层（见文件末尾）
srcs = $(rtl_srcs) $(sim_dev_srcs)

# `include 文件（mctrl_signal_bitmap_v2.vh）在 $(RTL_DIR) 下，
# iverilog 不按「包含文件所在目录」查找，必须显式给 -I
rtl_inc = -I $(RTL_DIR)

assembler ?= $(ROOT)/tools/assembler/bin/myrisc32-none-abi-as

ASM_DIR  := $(ROOT)/tools/assembler
ASM_SRCS := $(wildcard $(ASM_DIR)/src/*.c) $(wildcard $(ASM_DIR)/src/*.h) \
            $(ASM_DIR)/Makefile

$(assembler): $(ASM_SRCS)
	$(MAKE) -C $(ASM_DIR)

SIM_DIR ?= /tmp

asm_src ?= data/test-instr/example.asm

cputb = $(SIM_DIR)/a.out
append_flags=""
flags = -s cputb -D test -D sim -D RAM_INIT $(append_flags) -o $(cputb)

base_tb ?= $(ROOT)/tbs/cputb.v

# 汇编器输出字节级 hex；宽 RAM 的 $readmemh 要字级 hex。
# /tmp/main.hex 由 build_asm / test_c_language / full_c_compile 产出，单独 make build
# 时可能还不存在，所以用 -f 挡一下（vvp 里缺文件只是 warning，RAM 保持清零）。
hex2words:
	@if [ -f /tmp/main.hex ]; then \
	  python3 $(ROOT)/tools/hex2words.py /tmp/main.hex /tmp/main_words.hex; \
	else \
	  echo "（/tmp/main.hex 不存在，跳过 hex2words，RAM 保持清零）"; \
	fi

build: hex2words
	iverilog $(rtl_inc) $(srcs) $(base_tb) $(flags)
run:
	$(cputb)

# 远程调试测试平台（文件 IPC，配合 debug_cli.py 使用）
# 注意必须带 -D test：tb 用 soc.cu.mc.step 判指令边界，而 step 只在 ifdef test 里存在（mcode_ctrl_v2.v:64）
cputb-remote:
	iverilog $(rtl_inc) -D test -D sim -g 2012 -s cputb_remote -o $(SIM_DIR)/a_remote.vvp \
	$(srcs) tbs/cputb-remote.v
	@echo "编译成功：$(SIM_DIR)/a_remote.vvp"
	@echo "运行：vvp $(SIM_DIR)/a_remote.vvp"

# 手动轨迹平台（不是自动回归）：exti 常高、只打逐拍 PC/指令，无断言。
# 自动回归用 `make intr_ctrl_tb`（组件）和 test-instr/autotest/run_intr_cpu.sh（CPU 级）。
# 镜像来源与 build 一致：/tmp/main.hex -> /tmp/main_words.hex。
test_intr: hex2words
	iverilog $(rtl_inc) $(srcs) tbs/cputb-exti.v \
	-s cputb_exti -D test -D sim -D RAM_INIT -D usart1_tty_rx -o "$(SIM_DIR)/a.out"

mul32_tb:
	iverilog -g 2012 -s mul32_tb \
	    -o "$(SIM_DIR)/mul32_tb.vvp" \
	    "$(RTL_DIR)/mul32.v" "$(ROOT)/test-instr/autotest/mul32_tb.v"
	vvp "$(SIM_DIR)/mul32_tb.vvp" 2>&1 | tee "$(SIM_DIR)/mul32_tb.log"
	@grep -q "^MUL32 RESULT: PASS" "$(SIM_DIR)/mul32_tb.log" \
	    && echo "==> mul32_tb: PASS" \
	    || { echo "==> mul32_tb: FAIL"; exit 1; }

intr_ctrl_tb:
	iverilog $(rtl_inc) -g 2012 -s intr_ctrl_tb \
	    -o "$(SIM_DIR)/intr_ctrl_tb.vvp" \
	    "$(RTL_DIR)/intr_ctrl.v" "$(ROOT)/test-instr/autotest/intr_ctrl_tb.v"
	vvp "$(SIM_DIR)/intr_ctrl_tb.vvp" "+vcd=$(SIM_DIR)/intr_ctrl.vcd" 2>&1 \
	    | tee "$(SIM_DIR)/intr_ctrl.log"
	@grep -q "^INTRCTRL RESULT: PASS" "$(SIM_DIR)/intr_ctrl.log" \
	    && echo "==> intr_ctrl_tb: PASS" \
	    || { echo "==> intr_ctrl_tb: FAIL"; exit 1; }

timer_tb:
	iverilog -g 2012 -s hsbus_timer_tb \
	    -o "$(SIM_DIR)/hsbus_timer_tb.vvp" \
	    "$(TIMERS_DIR)/hsbus_timer.v" "$(TIMERS_DIR)/hsbus_timer-tb.v"
	vvp "$(SIM_DIR)/hsbus_timer_tb.vvp" "+vcd=$(SIM_DIR)/hsbus_timer.vcd" 2>&1 \
	    | tee "$(SIM_DIR)/hsbus_timer.log"
	@grep -q "^TIMER RESULT: PASS" "$(SIM_DIR)/hsbus_timer.log" \
	    && echo "==> timer_tb: PASS" \
	    || { echo "==> timer_tb: FAIL"; exit 1; }

timer_pair_tb:
	iverilog -g 2012 -s hsbus_timer_pair_tb \
	    -o "$(SIM_DIR)/hsbus_timer_pair_tb.vvp" \
	    "$(TIMERS_DIR)/hsbus_timer.v" "$(TIMERS_DIR)/hsbus_timer_pair.v" \
	    "$(TIMERS_DIR)/hsbus_timer_pair-tb.v"
	vvp "$(SIM_DIR)/hsbus_timer_pair_tb.vvp" "+vcd=$(SIM_DIR)/hsbus_timer_pair.vcd" 2>&1 \
	    | tee "$(SIM_DIR)/hsbus_timer_pair.log"
	@grep -q "^TIMERPAIR RESULT: PASS" "$(SIM_DIR)/hsbus_timer_pair.log" \
	    && echo "==> timer_pair_tb: PASS" \
	    || { echo "==> timer_pair_tb: FAIL"; exit 1; }

# CPU 级端到端：走完整的 SoC + 微码 + 汇编器（脚本见 test-instr/autotest/）。
# 这条**能测到地址译码和 irq 接线**，前两条不能。
timer_cpu:
	bash "$(ROOT)/test-instr/autotest/run_timer_cpu.sh"

sdram_tb:
	iverilog -g 2012 -s sdram_dev_tb \
	    -o "$(SIM_DIR)/sdram_dev_tb.vvp" \
	    "$(SDRAM_DIR)/sdram_32b.v" "$(SDRAM_DIR)/sdr_model.v" \
	    "$(SDRAM_DIR)/hsb_sdram.v" "$(SDRAM_DIR)/hsb_sdram_cfg.v" \
	    "$(SDRAM_DIR)/hsb_sdram_win.v" "$(SDRAM_DIR)/sdram_dev.v" \
	    "$(SDRAM_DIR)/sdram_dev-tb.v"
	vvp "$(SIM_DIR)/sdram_dev_tb.vvp" "+vcd=$(SIM_DIR)/sdram_dev.vcd" 2>&1 \
	    | tee "$(SIM_DIR)/sdram_dev.log"
	@grep -q "RESULT: PASS" "$(SIM_DIR)/sdram_dev.log" \
	    && echo "==> sdram_tb: PASS" \
	    || { echo "==> sdram_tb: FAIL"; exit 1; }

commit:
	git add .
	git commit -m "$(shell date)"
test_hscb_ram:
	iverilog handshake_bus_cache_ram.v tbs/hsbc_ram_tb.v -o $(SIM_DIR)/tb
	$(SIM_DIR)/tb

build_asm:
	./tools/assembler/bin/parser_test -i $(asm_src) \
	-o data/ram_init.hex -f hex

main_src ?= /tmp/main.c

test_c_language: $(assembler)
	./tools/tcc-src/myrisc32-none-abi-tcc -S $(main_src) \
	-I ./tools/tcc-src/include/ -o /tmp/main.asm
	$(assembler) -i /tmp/main.asm \
	 -o /tmp/main.hex -f hex 
	cp /tmp/main.hex ./data/ram_init.hex
	python3 ./tools/hex2words.py /tmp/main.hex /tmp/main_words.hex
	$(cputb)

usart_ctrl_tb:
	iverilog tbs/usart-ctrl-tb.v legacy/usart/usart-tx.v legacy/usart/usart-rx.v legacy/usart/usart-controller.v legacy/usart/fifo_32B.v  -o $(SIM_DIR)/utb

CPROC ?= $(ROOT)/tools/cproc-qbe-cc/cproc/cproc
QBE   ?= $(ROOT)/tools/cproc-qbe-cc/qbe-1.2/qbe
QBE_DIR = $(ROOT)/tools/cproc-qbe-cc/qbe-1.2

$(QBE): $(wildcard $(QBE_DIR)/myrisc32/*.c) $(QBE_DIR)/Makefile
	$(MAKE) -C $(QBE_DIR)

ssa="/tmp/main.ssa"
asm="/tmp/main.asm"
dias="/tmp/main.dias.asm"
hex="/tmp/main.hex"

full_c_compile: $(assembler) $(QBE)
	@echo "=== 1/4 cproc : $(main_src) → $(ssa) ==="
	$(CPROC) -emit-qbe -I $(ROOT)/stdlib -I $(ROOT)/devices $(main_src) -o $(ssa)
	@echo ""
	@echo "=== 2/4 qbe : $(ssa) → $(asm) ==="
	$(QBE) -o $(asm) $(ssa)
	@echo ""
	@echo "=== 3/4 as : crt0.s + $(asm) → $(hex) ==="
	# crt0（设栈顶 + 跳 main）是一份**普通汇编**，在这里当第一个输入传进去。
	# ⚠ 必须排第一：复位向量硬连线到 0，段基址按命令行顺序分配。
	$(assembler) \
		-i $(QBE_DIR)/myrisc32/crt0.s \
		-i $(asm) \
		-o $(hex) -f hex
	@echo ""
	@echo "=== 4/4 disasm : $(hex) → $(dias) ==="
	$(assembler) -d $(hex) \
		-o $(dias)
	@echo ""
	@echo " 完成：$(main_src) → $(hex)"
dbg_hex ?= /tmp/dbg_program.hex

$(dbg_hex): $(ROOT)/tops/blinky/gpio_blink.s $(assembler)
	$(assembler) -i $(ROOT)/tops/blinky/gpio_blink.s -o $(dbg_hex) -f hex

# 调试控制台（P3.5）的组件测试镜像：程序**在前**（复位向量在 0）、
# dbg_con.s 的 dbg_putc 在**后**，两份一起链接 —— 这样仿真同时验 RTL 那条
# CSR 15 通路和那 36 字节（9 条指令）的汇编原语。
dbg_con_hex ?= /tmp/dbg_con_prog.hex

$(dbg_con_hex): $(ROOT)/tops/dbg/prog/dbg_con_test.s \
                $(ROOT)/devices/dbg-con/dbg_con.s $(assembler)
	$(assembler) -i $(ROOT)/tops/dbg/prog/dbg_con_test.s \
	             -i $(ROOT)/devices/dbg-con/dbg_con.s -o $(dbg_con_hex) -f hex

bus_pipe_flag ?= -D BUS_PIPE

# 路径全部用 $(ROOT)/... 拼：这样从仓库根和从 tops/dbg/ 里 make 都能跑。
# vvp 必须 cd 到仓库根 —— mcode_ctrl_v2.v 用的是 ./data/*.hex 相对路径。
dbg-sim: $(dbg_hex) $(dbg_con_hex)
	iverilog -D DBG -D test -D sim $(bus_pipe_flag) ${EXTRA_DEFS:-} $(rtl_inc) -s dbg_tb \
	  -o $(SIM_DIR)/dbg_tb.vvp $(srcs) $(dbg_srcs) $(ROOT)/tbs/dbg-tb.v
	cd $(ROOT) && vvp $(SIM_DIR)/dbg_tb.vvp

jal-tb: $(assembler)
	$(assembler) -i $(ROOT)/tops/dbg/prog/jal_call.s -o /tmp/main.hex -f hex
	python3 $(ROOT)/tools/hex2words.py /tmp/main.hex /tmp/main_words.hex
	iverilog -D test -D sim -D RAM_INIT $(rtl_inc) -s jal_tb \
	  -o $(SIM_DIR)/jal_tb.vvp $(srcs) $(ROOT)/test-instr/autotest/jal-tb.v
	cd $(ROOT) && vvp $(SIM_DIR)/jal_tb.vvp

fifo:
	cd devices/virt-usart-term/ && rm in out -f && mkfifo in out

# 许可驱动调试测试平台（FIFO 输入 + $display 输出，配合 cat > fifo 使用）
# 注意：vvp 需从项目目录运行，否则 $readmemh 找不到 data/ 下的文件

vpi:
	iverilog-vpi devices/virt-usart-term/vpi_fifo.c
	cp vpi_fifo.vpi $(SIM_DIR)/
	rm vpi_fifo.*

fifos=$(SIM_DIR)/debugger.fifo $(SIM_DIR)/virt_term_in $(SIM_DIR)/virt_term_out
cputb-dbgr-v2-vpi:
	iverilog $(rtl_inc) -D test -D sim -D USE_USART -g 2012 -s cputb_dbgr \
	-o $(SIM_DIR)/dbgr_v2.vvp $(srcs) tbs/debugger-v2/tb.v
	@echo "编译成功：$(SIM_DIR)/dbgr_v2.vvp"
	rm -f $(fifos)
	mkfifo $(fifos)
	@echo "运行 VPI 模式：cd $(CURDIR) && vvp -m $(VPI_OUT) $(SIM_DIR)/dbgr_v2.vvp"

cputb-dbgr-v2-vpi-run:
	cd $(CURDIR) && vvp -m $(SIM_DIR)/vpi_fifo.vpi \
	$(SIM_DIR)/dbgr_v2.vvp & cat >$(SIM_DIR)/debugger.fifo

usart1_tty_use:
	@echo "=== USART TTY (VPI 模式) ==="
	@echo "  CPU 输出 <- 屏幕: cat $(SIM_DIR)/virt_term_out"
	@echo "  键盘输入 -> CPU: cat > $(SIM_DIR)/virt_term_in"
	@echo "  Ctrl+C 退出"
	@echo "=============================="
	cat $(SIM_DIR)/virt_term_out & cat > $(SIM_DIR)/virt_term_in

# 清理残留 VVP 进程和 FIFO
clean-vvp:
	@pkill -9 -x vvp 2>/dev/null || true
	@rm -f $(SIM_DIR)/debugger.fifo $(SIM_DIR)/dbg_cmd.fifo $(SIM_DIR)/dbg_rsp.txt $(SIM_DIR)/cmd_bytes.txt $(SIM_DIR)/sim_v2.txt
	@echo "已清理 VVP 进程和临时文件"

# 清理
clean: clean-vvp board_clean
	rm -f $(SIM_DIR)/a.out $(SIM_DIR)/tb $(SIM_DIR)/addi_tb $(SIM_DIR)/dbgr_v2.vvp $(SIM_DIR)/a_remote.vvp *.vcd

#      include $(ROOT)/Makefile

# 工具链
synthesizer ?= yosys
pnr_tool    ?= nextpnr-himbaechel
packer      ?= gowin_pack
burner      ?= openFPGALoader
# assembler 定义在文件上方（必须在规则之前，见那里的说明）

# 器件 / 板卡
DEVICE   ?= GW2AR-LV18QN88C8/I7
FAMILY   ?= GW2A-18C
BOARD    ?= tangnano20k
OSS_ENV  ?= /home/share/appimages/oss-cad-suite/environment

build_save ?= 0
ifeq ($(build_save),1)
  BUILD_DIR ?= build
else
  BUILD_DIR ?= /tmp/myrisc-build/$(notdir $(CURDIR))
endif

# 板级文件（默认指向 tops/blinky，便于在仓库根直接 make bit）
# 注意：变量名带 board_ 前缀，避免与上方 full_c_compile 段里的
#       asm / hex（C 编译流程的 /tmp 中间文件）重名。
top_src   ?= tops/blinky/pico_top.v
top       ?= $(basename $(notdir $(top_src)))
cst       ?= tops/blinky/pico.cst
board_asm ?= tops/blinky/gpio_blink.s
board_hex ?= $(BUILD_DIR)/$(notdir $(board_asm:.s=.hex))
prog      ?= $(board_hex)
extra_flags ?=

ram_init_flag ?= -D RAM_INIT

# 产物文件名前缀。根 Makefile 直接 make 时构建的是 tops/blinky 的 pico_top，
# 所以默认 pico；板卡目录在 include 之前用 `out_tag := ...` 覆盖即可。
out_tag ?= pico
synth_file ?= $(BUILD_DIR)/$(out_tag)_syn.json
pnr_file   ?= $(BUILD_DIR)/$(out_tag)_pnr.json
bit_file   ?= $(BUILD_DIR)/$(out_tag).fs

log        ?= 1
log_file   ?= $(BUILD_DIR)/$(out_tag)_build.log
ifeq ($(log),1)
  LOG_NEW = : > $(log_file)
  LOG_HDR = printf '\n===== %s : %s : %s =====\n' '$(out_tag)' '$(notdir $@)' "$$(date '+%F %T')" >> $(log_file)
  LOGTEE  = 2>&1 | tee -a $(log_file)
  $(synth_file): SHELL := /bin/bash
  $(synth_file): .SHELLFLAGS := -o pipefail -c
  $(pnr_file): SHELL := /bin/bash
  $(pnr_file): .SHELLFLAGS := -o pipefail -c
  $(bit_file): SHELL := /bin/bash
  $(bit_file): .SHELLFLAGS := -o pipefail -c
else
  LOG_NEW = :
  LOG_HDR = :
  LOGTEE  =
endif

# sim_cells.v 是厂商原语（BUFG 等）的**仿真替身**，整个文件用 `__ICARUS__`
# 包着：iverilog 预定义它 -> 替身生效；yosys 不定义 -> 对综合完全透明（展开为
# 空），不会和 Gowin 原语库里的真原语撞成重复定义。所以它两边都能进这个清单。
board_srcs = $(rtl_srcs) $(board_extra_srcs) $(top_src) $(RTL_DIR)/sim_cells.v

# 规则
all: $(bit_file)
bit: $(bit_file)

$(board_hex): $(board_asm) $(assembler)
	@mkdir -p $(BUILD_DIR)
	$(assembler) -i $(board_asm) -o $(board_hex) -f hex

$(synth_file): $(board_srcs) $(prog)
	@mkdir -p $(BUILD_DIR)
	@$(LOG_NEW)
	@$(LOG_HDR)
	cp $(prog) /tmp/main.hex
	python3 $(ROOT)/tools/hex2words.py /tmp/main.hex /tmp/main_words.hex $(LOGTEE)
	$(synthesizer) $(extra_flags) $(ram_init_flag) -p "read_verilog -I $(RTL_DIR) $(board_srcs); \
	synth_gowin -family gw2a -top $(top) -json $(synth_file)" $(LOGTEE)

pnr_freq ?= 30 #最低保障，为55的时候最高可达71MHz
pnr_heap_timeout ?=
# 空值时不传这个参数 —— nextpnr 不接受后面没有数字的
# --placer-heap-cell-placement-timeout。
pnr_placer_args = $(if $(strip $(pnr_heap_timeout)),--placer-heap-cell-placement-timeout $(pnr_heap_timeout))
$(pnr_file): $(synth_file) $(cst)
	@mkdir -p $(BUILD_DIR)
	@$(LOG_HDR)
	$(pnr_tool) $(pnr_placer_args) --json $(synth_file) --write $(pnr_file) \
		--device $(DEVICE) \
		--vopt family=$(FAMILY) \
		--vopt cst=$(cst) --freq $(pnr_freq) \
		$(LOGTEE)

$(bit_file): $(pnr_file)
	@mkdir -p $(BUILD_DIR)
	@$(LOG_HDR)
	$(packer) -d $(FAMILY) -o $(bit_file) $(pnr_file) $(LOGTEE)

synth: $(synth_file)
pnr:   $(pnr_file)
pack:  $(bit_file)

check board_check:
	iverilog $(extra_flags) -I $(RTL_DIR) -s $(top) -o $(SIM_DIR)/board_check.vvp $(board_srcs)
	@echo "elaborate OK -> $(SIM_DIR)/board_check.vvp"

just_run:
	bash -c "source $(OSS_ENV); $(burner) -b $(BOARD) $(bit_file)"

flash: $(bit_file)
	bash -c "source $(OSS_ENV); $(burner) -f -b $(BOARD) $(bit_file)"

board_clean:
	rm -rf $(BUILD_DIR)
