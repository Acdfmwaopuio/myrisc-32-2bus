# threads/use_csr/Makefile —— 照着 ../handwr/Makefile 改的，只多支持一个 .asm
ROOT    := ../..
# ⚠ BUILD 可覆盖（默认 build）。仿真 runner 必须传一个**别的**目录：
#   这里产出的 hex 是给人直接下载上板的，仿真版（-DTICK_CYCLES=... 之类）一旦
#   落进同一个目录，`make` 会因为 .mo 比源码新而"无事可做"，人就会把仿真参数
#   刷到板子上 —— 现象是"程序行为变了但看不出来为什么"。这个坑已经踩过一次。
BUILD   ?= build
NAME    := use_csr

STDLIB  := $(ROOT)/stdlib
CC_DIR  := $(ROOT)/tools/cproc-qbe-cc
CPROC   := $(CC_DIR)/cproc/cproc
QBE     := $(CC_DIR)/qbe-1.2/qbe
CRT0    := $(CC_DIR)/qbe-1.2/myrisc32/crt0.s
AS      := $(ROOT)/tools/assembler/bin/myrisc32-none-abi-as
LD      := $(ROOT)/tools/assembler/bin/myrisc32-none-abi-ld
DBG     := $(ROOT)/tops/dbg/dbg_host.py

SRCS    := main.c tm.c threads.c
ASMSRC  := tm_arch.asm threads_arch.asm
PRIMARY := main.c

INC     := -I . -I $(ROOT)/devices/std-uart -I $(STDLIB)
CFLAGS  ?=
DM_PORT ?= /dev/ttyUSB2

COBJS   := $(addprefix $(BUILD)/,$(SRCS:.c=.mo))
POBJ    := $(BUILD)/$(PRIMARY:.c=.mo)
AOBJS   := $(addprefix $(BUILD)/,$(ASMSRC:.asm=.mo))
CRTOBJ  := $(BUILD)/crt0.mo
HEX     := $(BUILD)/$(NAME).hex
MAP     := $(BUILD)/$(NAME).map

.PHONY: all tools prog clean
all: $(HEX)

# 见 handwr/Makefile 的说明：关掉 make 对 build/*.asm 这个中间产物的自动清理，
# 留着给人看生成的汇编。
.SECONDARY:

tools:
	$(MAKE) -s -C $(CC_DIR)/qbe-1.2
	$(MAKE) -s -C $(ROOT)/tools/assembler

$(BUILD):
	mkdir -p $@

# C 侧：%.c -> build/%.asm -> build/%.mo
$(BUILD)/%.mo: $(BUILD)/%.asm
	$(AS) -c -i $< -o $@

$(BUILD)/%.asm: %.c | $(BUILD)
	$(CPROC) -emit-qbe $(INC) $(CFLAGS) $< -o $(BUILD)/$*.ssa
	$(QBE) -o $@ $(BUILD)/$*.ssa

# 手写汇编侧：源目录里的 %.asm -> build/%.mo
#   ⚠ 用**静态模式规则**（显式列出 $(AOBJS)），不要写成 `$(BUILD)/%.mo: %.asm`：
#     后者会和上面那条 `$(BUILD)/%.mo: $(BUILD)/%.asm` 撞在一起、由 make 挑，
#     handwr 只有一个 .asm 时用 `$(AOBJ): $(ASMSRC)` 没事，这里有两个就得写死。
$(AOBJS): $(BUILD)/%.mo: %.asm | $(BUILD)
	$(AS) -c -i $< -o $@

$(CRTOBJ): $(CRT0) | $(BUILD)
	$(AS) -c -i $< -o $@

# ⚠ 含 _start 的那个 .o（$(CRTOBJ)）必须排第一：复位向量硬连线到 0，
#   段基址按命令行顺序分配。（`_start` 已经标了 .globl，那是解决**符号解析**，
#   解决不了**布局**。）
$(HEX): $(CRTOBJ) $(COBJS) $(AOBJS)
	$(LD) -o $@ -f hex --map $(CRTOBJ) $(POBJ) $(filter-out $(POBJ),$(COBJS)) $(AOBJS) > $(MAP) 2>&1 || { cat $(MAP); exit 1; }
	@if grep -q '未定义符号' $(MAP); then cat $(MAP); exit 1; fi
	@sed -n '/段布局/,/^$$/p' $(MAP)

prog: $(HEX)
	python3 $(DBG) --prog $(HEX) --port $(DM_PORT) --secs 30

clean:
	rm -rf $(BUILD)
