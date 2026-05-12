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

# 清理
clean:
	rm -f /tmp/a.out /tmp/tb /tmp/addi_tb *.vcd

