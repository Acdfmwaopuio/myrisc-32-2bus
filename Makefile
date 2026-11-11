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

# ==== 源文件清单 ====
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

# 调试子系统（DM 本体 + 它自己的 UART）自成一套，源文件放在 tops/dbg/ 下 ——
# 与 tops/uart-mem 把 uart_mem_core.v 放在本目录是同一个组织方式。
# 它只被 soc_v2.v 的 `ifdef DBG` 块例化，所以**不进 rtl_srcs**：默认板级构建
# （blinky）的源文件清单与加调试之前一字不差，也不必解析这两个文件。
# 需要 DBG 的地方（dbg-sim 目标、将来的 tops/dbg/Makefile）自己把它加进源文件列表。
# ⚠ 这里**不再**列 devices/std-uart/*.v：uart_dev.v 现在常驻 rtl_srcs（片上串口
#   也用它），再列一遍就会在源文件列表里出现两次。DBG 与片上串口共用那一份实现。
dbg_srcs = $(ROOT)/tops/dbg/dbg.v

# 板卡可选的额外源文件：板卡目录在 include **之前**用递归变量给
# （如 tops/dbg/Makefile 里的 `board_extra_srcs = $(dbg_srcs)`）。
# 之所以要这个变量、而不是让板卡 include 之后去改 rtl_srcs：
#   $(synth_file): $(board_srcs) $(prog)
# 这个依赖列表在**解析时**就展开了，include 之后再改只会改到配方里的那一份，
# 改不到依赖（同一个坑 tops/uart-test/Makefile 顶部有详细说明）。
board_extra_srcs ?=

# 仅仿真使用的设备模型（虚拟终端，被 tbs/debugger-v2/tb.v 等实例化）
sim_dev_srcs = \
  $(addprefix $(ROOT)/devices/virt-usart-term/,virt-term-rx.v virt-term-tx.v virt-term.v)

# 仿真用源文件；板级构建用 $(rtl_srcs) + 板级顶层（见文件末尾）
srcs = $(rtl_srcs) $(sim_dev_srcs)

# `include 文件（mctrl_signal_bitmap_v2.vh）在 $(RTL_DIR) 下，
# iverilog 不按「包含文件所在目录」查找，必须显式给 -I
rtl_inc = -I $(RTL_DIR)

# ---- 汇编器 ----
# bin/ 不进版本库（tools/assembler/.gitignore 里忽略），而且**汇编器源码的改动
# 会改变它接受的语言**：lexer.c 修过之后 "-0x800" 这种负十六进制字面量才可用，
# 而新内存图（doc/dma-design.md §3）的程序全靠这种写法。所以这里做两件事：
#
#   1. 在**所有规则之前**定义 assembler。make 的依赖列表是解析时就展开的，
#      定义写在规则后面的话，前面那些 `$(assembler)` 会展开成空串，
#      依赖静默丢失 —— 正是"改了 lexer.c 却仍用旧二进制"的根源。
#   2. 给出「源码 → 二进制」的规则，凡是用汇编器的目标都依赖它。
#
# 效果：`make dbg-sim` / 板级构建 / 各 autotest 脚本都会在需要时自动重编，
# 拿不到旧二进制，也就不可能拿到假失败。
assembler ?= $(ROOT)/tools/assembler/bin/myrisc32-none-abi-as

ASM_DIR  := $(ROOT)/tools/assembler
ASM_SRCS := $(wildcard $(ASM_DIR)/src/*.c) $(wildcard $(ASM_DIR)/src/*.h) \
            $(ASM_DIR)/Makefile

$(assembler): $(ASM_SRCS)
	$(MAKE) -C $(ASM_DIR)

# ---- 临时产物目录 ----
# 仿真产物（.vvp / .vcd）一律写这里：/tmp 是 tmpfs 内存盘，不落盘、不磨损
# SSD。这些文件没有留存价值，堆在仓库里只会白白增加写入量。
# （full_c_compile 那条 C 编译流程的中间文件也是直接写 /tmp 的，本来就落不了
#   盘，所以没有改用它；main_src 是输入，同样保持用户的 /tmp/main.c 约定。）
# 综合产物的位置另见下方「中间产物目录」，那个受 build_save 控制。
SIM_DIR ?= /tmp

asm_src ?= data/test-instr/example.asm

cputb = $(SIM_DIR)/a.out
append_flags=""
# 仿真构建要带 -D sim -D RAM_INIT：
#   -D sim      宽 RAM 在 initial 里清零（等价旧 virt_sram 的 `ifdef test` 清零），
#               否则程序没写过的字读到 x，判据全废。
#   -D RAM_INIT 宽 RAM 从 /tmp/main_words.hex 载入程序（等价旧 virt_sram 无条件
#               读 /tmp/main.hex）。注意那是**字**级 hex，所以下面先 hex2words 转一遍。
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

# 中断控制器 intr_ctrl 单元测试：不跑 CPU，直接驱动它的 req_* 握手口。
# 只编译 intr_ctrl.v 一个文件，所以不依赖微码/汇编/总线。
# 结论行 "INTRCTRL RESULT: PASS/FAIL" 在 $(SIM_DIR)/intr_ctrl.log，退出码 0/1。
# 乘法器组件测试：**64 位积的两个半部分**分别统计。
#   ISA 层面的 mulu/muliu 只取低 32 位，所以高半部分错了 run_muldiv.sh 抓不到；
#   而 alu.v 的 OP_MULH 取的就是高半部分。详见 test-instr/autotest/mul32_tb.v 文件头。
#   只编译 mul32.v 一个文件，不依赖微码/汇编/总线，任何目录都能跑。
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

# 定时器/计数器单元测试（设备在 devices/timers/ 下，**不跑 CPU**）：
#   timer_tb      —— 单通道 hsbus_timer（24 项：定时语义 + 计数器模式）
#   timer_pair_tb —— 两通道共用一个总线口的 hsbus_timer_pair（12 项：通道隔离）
#   timer_cpu     —— **CPU 级端到端**（跑整个 SoC + 微码 + 汇编器）：验 MMIO 地址
#                    （0xFFFF_EC00/+0x10）与 irq0/irq1 的接线，8 项
# 前两个只编译 devices/timers/ 下的文件，所以**不受 rtl_srcs 里任何改动影响**
#（rtl_srcs 坏了这两个目标照样能跑，反之亦然）；timer_cpu 走的是整机，会被
# rtl_srcs 影响。
# 结论行在 $(SIM_DIR)/<name>.log，退出码 0/1。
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

# SDRAM 独立设备单元测试（**不跑 CPU**，只编译 devices/sdram/ 下的文件）。
#   被测：窗口层（字节地址/非对齐）→ 字级层（对齐字+字节使能）→ sdram_32b → 颗粒模型。
#   本目标只跑**正例**；完整回归（正例 + 6 个负例，负例证明测试不是空跑）在
#   devices/sdram/run.sh，用 `bash devices/sdram/run.sh all` 跑：
#     负例靠 python 往 RTL 里注入错误再编译，不适合塞进 Makefile。
#   ⚠ sdr_model.v 是**仿真专用**颗粒模型（内含 8MB 存储阵列），**不要**加进 rtl_srcs。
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

# === C 编译全流程（cproc → qbe → as → disasm）===
# 用法：make full_c_compile main_src=path/to/file.c
#
# ⚠ 这里原来写的是绝对路径 /home/user/srcs/cproc-qbe-cc/...，那个目录**不存在**
#   （工具链在仓库的 tools/ 下），所以这个目标一直是坏的。改成相对 $(ROOT)。
CPROC ?= $(ROOT)/tools/cproc-qbe-cc/cproc/cproc
QBE   ?= $(ROOT)/tools/cproc-qbe-cc/qbe-1.2/qbe
#
# ⚠ 还有一个更容易踩的：qbe 的 myrisc32 后端源码在
#   tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c，它的 crt0 里写死了栈顶。
#   新内存图（低 32K RAM）之后那里必须改成 `lui sp, 0x4`，而**源码改了必须重编
#   qbe**（`make -C tools/cproc-qbe-cc/qbe-1.2`），否则程序用的还是旧二进制 →
#   栈落在 0x10000 那个未分配空洞里，现象是"能跑但一用栈就错"，极难查。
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
# ==== 硬件调试模块（dbg_top）的仿真自查 ====
# 与 tops/uart-mem 同一套思路：引脚级 UART 主机模型 + 端到端
# （下载程序 -> 复位 -> CPU 真的按下载的镜像跑起来）。
# 镜像由汇编器现场生成到 $(SIM_DIR)（tmpfs），所以 gpio_blink.s 一改自动跟上。
# vvp 必须从仓库根跑：镜像用绝对路径，而 mcode_ctrl_v2 用的是 ./data/*.hex。
# 镜像路径在 tbs/dbg-tb.v 里是硬编码的 /tmp/dbg_program.hex
# （沿用旧 virt_sram 硬编码 /tmp/main.hex 的那套约定），所以这里不跟 $(SIM_DIR) 走。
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

# ---- 板级默认开关：总线寄存器片（-D BUS_PIPE）----
# 与 `make -C tops/dbg full`（上板那条链）保持一致 —— **板级仿真要跑要上板的
# 那个配置**，否则测的和烧的是两个东西。
# ⚠ tops/dbg/Makefile 里也有一份同名 `?=`：它必须在 include 本文件**之前**就
#   定义好，才能进 `make full` 的 user_flags。两处值相同，谁先解析谁生效
#   （tops/dbg 先解析，所以那份总是赢；这里这份只服务从仓库根直接 make 的用法）。
# 关掉：make dbg-sim bus_pipe_flag=
bus_pipe_flag ?= -D BUS_PIPE

# 路径全部用 $(ROOT)/... 拼：这样从仓库根和从 tops/dbg/ 里 make 都能跑。
# vvp 必须 cd 到仓库根 —— mcode_ctrl_v2.v 用的是 ./data/*.hex 相对路径。
dbg-sim: $(dbg_hex) $(dbg_con_hex)
	iverilog -D DBG -D test -D sim $(bus_pipe_flag) ${EXTRA_DEFS:-} $(rtl_inc) -s dbg_tb \
	  -o $(SIM_DIR)/dbg_tb.vvp $(srcs) $(dbg_srcs) $(ROOT)/tbs/dbg-tb.v
	cd $(ROOT) && vvp $(SIM_DIR)/dbg_tb.vvp

# ==== jal 返回地址回写的回归测试 ====
# 仓库里所有程序都只用 `jal zero` 当跳转，所以这个 bug 一直测不出来；
# 这支程序（tops/dbg/prog/jal_call.s）真的做了函数调用与返回。
# 程序走 /tmp/main.hex 约定（旧 virt_sram 的路径约定保留），所以这里会覆盖那个文件
# （它是 tmpfs 里的中间产物，综合规则每次都会重新 cp 过去）。
# RAM_INIT 让 wide_ram 从 /tmp/main_words.hex（hex2words.py 转出来的字级 hex）
# 载入程序；-D sim 让它顺手把 RAM 清零，这样程序没写过的字不再是 x。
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
# VPI 非阻塞模式（推荐）—— 编译 + 运行一步到位
# ⚠ 必须带 -D USE_USART：这个 tb 的 virt_term 直接层次引用 soc.uc1.baud_clk 取位时钟
#   （SoC 不再为位时钟开端口），而 soc.uc1 只在 USE_USART 下存在。
#   不开这个宏，virt_term 的位时钟是常量，终端本来就是死的。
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

# ============================================================
#  板级构建（Gowin / Tang Nano 20K）
#
#  板卡目录（如 tops/blinky/）只需在 include 本文件之前给出板级变量：
#
#      ROOT      := ../..
#      top_src   := pico_top.v
#      cst       := pico.cst
#      board_asm := gpio_blink.s
#      out_tag   := pico            # 产物名前缀，默认就是 pico
#      include $(ROOT)/Makefile
#
#  源文件清单、工具链与下方规则均由本文件提供，综合命令也由本文件
#  拼好传给 yosys（没有单独的 syn.tcl，源文件清单只有一处）。
#  注意：这些规则里的相对路径以「执行 make 的目录」为基准，
#        因此板卡 Makefile 约定在板卡目录内执行（cd tops/blinky && make）。
#  综合产物默认进 /tmp，要留到硬盘上加 build_save=1（详见「中间产物目录」）。
# ============================================================

# ---- 工具链 ----
synthesizer ?= yosys
pnr_tool    ?= nextpnr-himbaechel
packer      ?= gowin_pack
burner      ?= openFPGALoader
# assembler 定义在文件上方（必须在规则之前，见那里的说明）

# ---- 器件 / 板卡 ----
DEVICE   ?= GW2AR-LV18QN88C8/I7
FAMILY   ?= GW2A-18C
BOARD    ?= tangnano20k
OSS_ENV  ?= /home/share/appimages/oss-cad-suite/environment

# ---- 中间产物目录 ----
# 综合 / 布局布线 / 打包的中间文件动辄几十到几百 MB，默认全部写到 /tmp
# （tmpfs 内存盘）：不落盘、不磨损 SSD，也不占仓库空间。
#   make bit                  产物在 /tmp/myrisc-build/<板卡目录>/
#   make bit build_save=1     产物落本目录下的 build/（与以前一致）
# 需要把比特流留到下次 make 复用、或者拿去烧写并留档时，才加 build_save=1。
# 注意 /tmp 掉电即失；另外下面按「执行 make 的目录」分一层子目录，免得在
# 仓库根 make 和进板卡目录 make 时互相覆盖。
build_save ?= 0
ifeq ($(build_save),1)
  BUILD_DIR ?= build
else
  BUILD_DIR ?= /tmp/myrisc-build/$(notdir $(CURDIR))
endif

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

# 上电缺省镜像：`-D RAM_INIT` 让 wide_ram.v 在上电时把 /tmp/main_words.hex
# $readmemh 进 RAM，于是**一上电 CPU 就在跑那支程序**（tops/dbg 默认是
# gpio_blink.s，LED0 会闪）。
#   要"上电 RAM 是空的、CPU 没程序可跑"就 `make ram_init_flag=`（清空这个变量）。
#   ⚠ 光清这个还不够 —— CPU 上电**仍然在跑**（只是跑一堆 0），
#     要连"跑"一起关掉见 tops/dbg/Makefile 的 `-D DBG_BOOT_HALT`。
ram_init_flag ?= -D RAM_INIT

# 产物文件名前缀。根 Makefile 直接 make 时构建的是 tops/blinky 的 pico_top，
# 所以默认 pico；板卡目录在 include 之前用 `out_tag := ...` 覆盖即可。
out_tag ?= pico
synth_file ?= $(BUILD_DIR)/$(out_tag)_syn.json
pnr_file   ?= $(BUILD_DIR)/$(out_tag)_pnr.json
bit_file   ?= $(BUILD_DIR)/$(out_tag).fs

# ---- 构建日志：默认把三个工具的**完整** stdout+stderr 同时送终端和 $(log_file) ----
#   make bit          -> 一份干净的完整 log（synth 那段先截断，pnr/pack 追加）
#   make bit log=0    -> 关掉，行为与加这段之前一字不差
#   make bit build_save=1 -> 日志跟着产物落进 build/ 留档，否则在 /tmp 里（掉电即失）
#
# ⚠ 为什么不能简单写 `cmd | tee -a log`：recipe 用的是 /bin/sh（本机是 dash），
#   既没有 pipefail 也没有 PIPESTATUS，管道会让 make 拿到 **tee 的退出码 0** ——
#   yosys/nextpnr 失败会被当成成功，然后拿着上一次的旧 json 继续往下走，
#   拿到一份看着像成功、实际是旧设计的结果。这是最坏的一种错。
#   所以下面只给这三个目标单独换成 bash+pipefail，**不动全局 SHELL** ——
#   仓库里还有几百条别的 recipe，global 改成 bash 会顺带改掉它们的 echo/转义行为。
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

# ---- 规则 ----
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
# ── 放置器每格的尝试次数上限（可选旋钮，默认不传）──────────────────────────
# ⚠ 参数是**除数 N**，不是次数。nextpnr -h 的原文：
#       allow placer to attempt up to max(10000, total cells^2 / N)
#       iterations to place a cell (int N, default: 8, 0 for no timeout)
#   所以 **N 越大尝试越少**：N=8 是默认值，N 小才更"耐心"，N=0 表示不设上限。
#
#   2026-10-18 踩过的坑（写在这里免得再犯）：`make full`（71% LUT）报
#   "Unable to find legal placement for ... MUX2_LUT7 after 86638867 attempts"，
#   当时以为"放大约束超时"能救，传了 9e8 —— 实际上把 attempts 从默认的几千万
#   压到了下限 10000，方向反了。后来那两次能摆下，是因为综合配置换成了只带
#   -D DBG 的 59% LUT 版本（.flags 变了），**不是这个参数的功劳**。全功能配置
#   那次失败是设计离放置器可行域太近，光加尝试次数救不了 —— 要降拥塞。
#
#   默认不传（= nextpnr 默认 N=8）。真要"再努力一点"：
#       make pnr pnr_heap_timeout=1     # 尝试次数 = 默认的 8 倍
#       make pnr pnr_heap_timeout=0     # 不设上限（可能非常久）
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

# ⚠ gowin_pack 的 `-d` 要的是 **chipdb 家族名（$(FAMILY)），不是完整型号**。
#   传 `GW2AR-LV18QN88C8/I7` 时 apycula 的正则会把它化简成 `GW2A-18`（尾部字母
#   被 `[A-Z]*` 吃掉），于是加载**非 C 版**的 chipdb —— 那一版的 X0Y10（左侧
#   SIP 焊盘，`IO_sdram_dq[2]` 正落在这儿）只有 IOBA、没有 IOBB，打包直接
#   `KeyError: 'IOBB'`（2026-10-17 踩到）。参考工程 sdram-32b-ctrl 用的就是
#   `-d $(FAMILY)`；nextpnr 那边本来用的也是 family ✓。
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
