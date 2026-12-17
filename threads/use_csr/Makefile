# threads/use_csr/Makefile —— 照着 ../handwr/Makefile 改的；手写汇编走 AOBJS 列表
# （现在只有 tm_arch.asm 一支，但仍保留"多个 .asm"的写法）。
ROOT    := ../..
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
ASMSRC  := tm_arch.asm
PRIMARY := main.c

INC     := -I . -I $(ROOT)/devices/std-uart -I $(STDLIB)
CFLAGS  ?=

SIPEED_DM ?= /dev/serial/by-id/*SIPEED*if01*
DM_PORT   ?= $(shell readlink -f $(SIPEED_DM) 2>/dev/null | head -1)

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

HDRS    := $(wildcard *.h)                    \
           $(wildcard $(ROOT)/devices/*.h)    \
           $(wildcard $(ROOT)/devices/*/*.h)  \
           $(wildcard $(STDLIB)/*.h)
$(AOBJS) $(CRTOBJ): Makefile

# C 侧：%.c -> build/%.asm -> build/%.mo
$(BUILD)/%.mo: $(BUILD)/%.asm
	$(AS) -c -i $< -o $@

$(BUILD)/%.asm: %.c $(HDRS) Makefile | $(BUILD)
	$(CPROC) -emit-qbe $(INC) $(CFLAGS) $< -o $(BUILD)/$*.ssa
	$(QBE) -o $@ $(BUILD)/$*.ssa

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
	@test -n "$(DM_PORT)" || { \
	    echo "✗ 找不到 DM 口（$(SIPEED_DM)）。"; \
	    echo "  插好 SIPEED 调试器；或用 DM_PORT=/dev/ttyUSBn 指定。"; \
	    ls -l /dev/serial/by-id/ 2>/dev/null; exit 1; }
	@test -e "$(DM_PORT)" || { echo "✗ DM 口 $(DM_PORT) 不存在"; exit 1; }
	@echo "→ DM 口 $(DM_PORT)"
	python3 $(DBG) --prog $(HEX) --port $(DM_PORT) --secs 30

clean:
	rm -rf $(BUILD)
