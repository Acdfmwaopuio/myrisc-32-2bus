# threads/handwr/Makefile
ROOT    := ../..
BUILD   := build
NAME    := handwr

STDLIB  := $(ROOT)/stdlib
CC_DIR  := $(ROOT)/tools/cproc-qbe-cc
CPROC   := $(CC_DIR)/cproc/cproc
QBE     := $(CC_DIR)/qbe-1.2/qbe
CRT0    := $(CC_DIR)/qbe-1.2/myrisc32/crt0.s
AS      := $(ROOT)/tools/assembler/bin/myrisc32-none-abi-as
LD      := $(ROOT)/tools/assembler/bin/myrisc32-none-abi-ld
DBG     := $(ROOT)/tops/dbg/dbg_host.py

SRCS    := main.c tm.c threads.c
ASMSRC  := tm_arch.asm
PRIMARY := main.c

INC     := -I . -I $(ROOT)/devices/std-uart -I $(STDLIB)
CFLAGS  ?=
DM_PORT ?= /dev/ttyUSB2

COBJS   := $(addprefix $(BUILD)/,$(SRCS:.c=.mo))
POBJ    := $(BUILD)/$(PRIMARY:.c=.mo)
AOBJ    := $(BUILD)/$(ASMSRC:.s=.mo)
CRTOBJ  := $(BUILD)/crt0.mo
HEX     := $(BUILD)/$(NAME).hex
MAP     := $(BUILD)/$(NAME).map

.PHONY: all tools prog clean
all: $(HEX)

# build/*.asm 是 `%.c -> %.asm -> %.mo` 这条链的**中间产物**。GNU make 默认会在
# 用完它们之后（包括构建失败收尾时）自己删掉，输出里就会冒出一行
#     rm build/threads.asm build/main.asm
# 看着像 Makefile 里写了 rm —— 其实没有，是 make 的中间文件清理。
# 加这个**空的** .SECONDARY 就是关掉它：所有目标都不再算中间产物，
# .asm 会留在 build/ 里给你看（查生成的汇编时很需要）。
# ⚠ 真正会删文件的只有 clean 里的 `rm -rf $(BUILD)`，那个要你自己敲 `make clean` 才跑。
.SECONDARY:

tools:
	$(MAKE) -s -C $(CC_DIR)/qbe-1.2
	$(MAKE) -s -C $(ROOT)/tools/assembler

$(BUILD):
	mkdir -p $@

# ⚠ qbe **不再**插 crt0（以前在"每次调用的第一个函数"前面插一份带 .globl
#   _start 的桩，三个 .c 就会撞出三份 _start）。现在 crt0 就是一份普通汇编，
#   由**要出可执行文件的那一步**当输入传进去 —— 也就是下面的 $(CRTOBJ)。
$(BUILD)/%.mo: $(BUILD)/%.asm
	$(AS) -c -i $< -o $@

$(BUILD)/%.asm: %.c | $(BUILD)
	$(CPROC) -emit-qbe $(INC) $(CFLAGS) $< -o $(BUILD)/$*.ssa
	$(QBE) -o $@ $(BUILD)/$*.ssa

$(AOBJ): $(ASMSRC) | $(BUILD)
	$(AS) -c -i $< -o $@

# crt0 模板汇编成一个普通目标文件，里面就 `_start: lui sp,0x4 / jal @main` 两条。
$(CRTOBJ): $(CRT0) | $(BUILD)
	$(AS) -c -i $< -o $@

# ⚠ 含 _start 的那个 .o（$(CRTOBJ)）必须排第一：复位向量硬连线到 0，
#   段基址按命令行顺序分配。
$(HEX): $(CRTOBJ) $(COBJS) $(AOBJ)
	$(LD) -o $@ -f hex --map $(CRTOBJ) $(POBJ) $(filter-out $(POBJ),$(COBJS)) $(AOBJ) > $(MAP) 2>&1 || { cat $(MAP); exit 1; }
	@if grep -q '未定义符号' $(MAP); then cat $(MAP); exit 1; fi
	@sed -n '/段布局/,/^$$/p' $(MAP)

prog: $(HEX)
	python3 $(DBG) --prog $(HEX) --port $(DM_PORT) --secs 30

clean:
	rm -rf $(BUILD)
