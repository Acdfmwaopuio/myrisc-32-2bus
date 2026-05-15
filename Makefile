.PHONY: build
alu_srcs = alu.v div32.v mul32.v
mem_srcs = handshake_bus_ram_64K.v virt_sram.v
srcs =  instruction_decoder.v pcptr.v cpu_main.v instr_reg.v \
regf.v mcode_ctrl_v2.v soc.v $(wildcard devices/**/*.v) \
intr_ctrl.v north_bridge.v $(alu_srcs) $(mem_srcs)  

asm_src ?= data/test-instr/example.asm

cputb = "/tmp/a.out"
append_flags=""
flags = -s cputb -D test $(append_flags) -o $(cputb)

base_tb ?= tbs/cputb.v

build:
	iverilog $(srcs) $(base_tb) $(flags)
run:
	$(cputb)

# 远程调试测试平台（文件 IPC，配合 debug_cli.py 使用）
cputb-remote:
	iverilog -g 2012 -s cputb_remote -o /tmp/a_remote.vvp \
	$(srcs) tbs/cputb-remote.v
	@echo "编译成功：/tmp/a_remote.vvp"
	@echo "运行：vvp /tmp/a_remote.vvp"

test_intr:
	iverilog $(srcs) tbs/cputb-exti.v \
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

# === C 编译全流程（cproc → qbe → as → disasm）===
# 用法：make full_c_compile main_src=path/to/file.c
CPROC = /home/user/srcs/cproc-qbe-cc/cproc/cproc
QBE   = /home/user/srcs/cproc-qbe-cc/qbe-1.2/qbe

ssa="/tmp/main.ssa"
asm="/tmp/main.asm"
dias="/tmp/main.dias.asm"
hex="data/ram_init.hex"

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
makefifo:
	cd devices/virt-usart-term/ && rm in out && mkfifo in out
# VPI 模块编译
VPIDIR  = devices/virt-usart-term
VPI_SRC = $(VPIDIR)/vpi_fifo.c
VPI_OUT = /tmp/vpi_fifo.vpi

$(VPI_OUT): $(VPI_SRC)
	iverilog-vpi $< -o $@

vpi_clean:
	rm -f $(VPI_OUT) $(VPIDIR)/vpi_fifo.o

# 许可驱动调试测试平台（FIFO 输入 + $display 输出，配合 cat > fifo 使用）
# 注意：vvp 需从项目目录运行，否则 $readmemh 找不到 data/ 下的文件
cputb-dbgr-v2:
	iverilog -D test -g 2012 -s cputb_dbgr -o /tmp/dbgr_v2.vvp $(srcs) tbs/debugger-v2/tb.v
	@echo "编译成功：/tmp/dbgr_v2.vvp"
	@test -p /tmp/debugger.fifo || { mkfifo /tmp/debugger.fifo; echo "创建 FIFO：/tmp/debugger.fifo"; }
	@echo "运行：cd $(CURDIR) && vvp /tmp/dbgr_v2.vvp"

cputb-dbgr-v2-fastrun:
	/tmp/dbgr_v2.vvp & cat >/tmp/debugger.fifo 

fifos=/tmp/debugger.fifo /tmp/virt_term_in /tmp/virt_term_out
# VPI 非阻塞模式（推荐）—— 编译 + 运行一步到位
cputb-dbgr-v2-vpi: $(VPI_OUT)
	iverilog -D test -g 2012 -s cputb_dbgr -o /tmp/dbgr_v2.vvp $(srcs) tbs/debugger-v2/tb.v
	@echo "编译成功：/tmp/dbgr_v2.vvp"
	rm -f $(fifos)
	mkfifo $(fifos)
	@echo "运行 VPI 模式：cd $(CURDIR) && vvp -m $(VPI_OUT) /tmp/dbgr_v2.vvp"

cputb-dbgr-v2-vpi-run: cputb-dbgr-v2-vpi
	cd $(CURDIR) && vvp -m $(VPI_OUT) /tmp/dbgr_v2.vvp & cat >/tmp/debugger.fifo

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
clean: clean-vvp
	rm -f /tmp/a.out /tmp/tb /tmp/addi_tb /tmp/dbgr_v2.vvp /tmp/a_remote.vvp *.vcd

