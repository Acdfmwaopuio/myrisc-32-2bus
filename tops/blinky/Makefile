# Tang Nano 20K 板级构建（只引出一个 GPIO）
#
#   make                                            综合+布局布线+打包 -> pico.fs
#   make just_run                                   下载到 SRAM（掉电即失）
#   make flash                                      烧到 Flash（掉电保留）
#   make check                                      iverilog 语法/连接检查
#   make extra_flags="-D USE_USART -D USE_MULDIV"   带上 usart 与乘除法
#
# 程序镜像：prog 指定的 hex 会在综合前拷到 /tmp/main.hex
# （virt_sram.v 用 $readmemh("/tmp/main.hex") 初始化片上存储器）
# 默认用 gpio_blink.s 汇编出来的 gpio_blink.hex；
# 想换程序：make prog=../data/ram_init.hex

DEVICE   := GW2AR-LV18QN88C8/I7
FAMILY   := GW2A-18C
BOARD    := tangnano20k
OSS_ENV  := /home/share/appimages/oss-cad-suite/environment

synthesizer = yosys
pnr_tool    = nextpnr-himbaechel
packer      = gowin_pack
burner      = openFPGALoader
assembler   = ../tools/assembler/bin/myrisc32-none-abi-as

top         ?= pico_top
asm         ?= gpio_blink.s
hex         ?= gpio_blink.hex
prog        ?= $(hex)
extra_flags ?=

srcs = pico_top.v \
       ../instruction_decoder.v ../pcptr.v ../cpu_2bus_ver.v ../instr_reg.v \
       ../regf.v ../mcode_ctrl_v2.v ../soc.v \
       ../devices/usart/fifo_32B.v ../devices/usart/usart-controller.v \
       ../devices/usart/usart-rx.v ../devices/usart/usart-tx.v \
       ../intr_ctrl.v ../north_bridge.v ../alu.v ../div32.v ../mul32.v \
       ../handshake_bus_ram_64K.v ../virt_sram.v

synth_file = pico_syn.json
pnr_file   = pico_pnr.json
bit_file   = pico.fs

.PHONY: all clean check just_run flash

all: $(bit_file)

$(hex): $(asm)
	$(assembler) -i $(asm) -o $(hex) -f hex

$(synth_file): $(srcs) $(prog)
	cp $(prog) /tmp/main.hex
	$(synthesizer) $(extra_flags) -p "read_verilog -I .. $(srcs); \
	synth_gowin -family gw2a -top $(top) -json $(synth_file)"

$(pnr_file): $(synth_file) pico.cst
	$(pnr_tool) --json $(synth_file) --write $(pnr_file) \
		--device $(DEVICE) \
		--vopt family=$(FAMILY) \
		--vopt cst=pico.cst

$(bit_file): $(pnr_file)
	$(packer) -d $(DEVICE) -o $(bit_file) $(pnr_file)

check:
	iverilog $(extra_flags) -I .. -s $(top) -o /tmp/pico_check.vvp $(srcs)
	@echo "elaborate OK -> /tmp/pico_check.vvp"

just_run:
	bash -c "source $(OSS_ENV); $(burner) -b $(BOARD) $(bit_file)"

flash: $(bit_file)
	bash -c "source $(OSS_ENV); $(burner) -f -b $(BOARD) $(bit_file)"

clean:
	rm -f $(synth_file) $(pnr_file) $(bit_file) $(hex)
