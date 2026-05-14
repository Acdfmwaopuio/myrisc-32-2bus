.PHONY: build
alu_srcs = alu.v div32.v mul32.v
mem_srcs = handshake_bus_ram_64K.v virt_sram.v
srcs =  instruction_decoder.v pcptr.v cpu_main.v instr_reg.v \
regf.v mcode_ctrl_v2.v soc.v $(wildcard devices/**/*.v) \
intr_ctrl.v north_bridge.v $(alu_srcs) $(mem_srcs)  

asm_src ?= data/test-instr/example.asm

cputb = "/tmp/a.out"
append_flags=""
flags = -s cputb -D test $(append_flags) -o $(cputb) #\
	 #-D usart1_tty

base_tb ?= tbs/cputb.v

build:
	iverilog $(srcs) $(base_tb) $(flags)
run:
	$(cputb)

# 远程调试测试平台（文件 IPC，配合 debug_cli.py 使用）
cputb-remote:
	iverilog -g 2012 -s cputb_remote -o /tmp/a_remote.vvp $(srcs) tbs/cputb-remote.v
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

full_c_compile:
	@echo "=== 1/4 cproc : $(main_src) → $(basename $(main_src)).ssa ==="
	$(CPROC) -emit-qbe $(main_src) -o $(basename $(main_src)).ssa
	@echo ""
	@echo "=== 2/4 qbe : $(basename $(main_src)).ssa → $(basename $(main_src)).asm ==="
	$(QBE) -o $(basename $(main_src)).asm $(basename $(main_src)).ssa
	@echo ""
	@echo "=== 3/4 as : $(basename $(main_src)).asm → data/ram_init.hex ==="
	./tools/assembler/bin/myrisc32-none-abi-as \
		-i $(basename $(main_src)).asm \
		-o data/ram_init.hex -f hex
	@echo ""
	@echo "=== 4/4 disasm : data/ram_init.hex → $(basename $(main_src)).dias.asm ==="
	./tools/assembler/bin/myrisc32-none-abi-as -d data/ram_init.hex \
		-o $(basename $(main_src)).dias.asm
	@echo ""
	@echo " 完成：$(main_src) → data/ram_init.hex"

# 清理
clean:
	rm -f /tmp/a.out /tmp/tb /tmp/addi_tb *.vcd

