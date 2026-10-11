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

# DM 口按 by-id 解析，别写 /dev/ttyUSBn —— 内核发号按枚举顺序，插拔顺序一变就错。
# 详见 use_csr/Makefile 里那段说明（2026-10-11 踩到：写死的 ttyUSB2 变成了 CH340，
# 刷机静默失败、板子一点输出都没有）。SIPEED 调试器 if01 才是 DM 口。
SIPEED_DM ?= /dev/serial/by-id/*SIPEED*if01*
DM_PORT   ?= $(shell readlink -f $(SIPEED_DM) 2>/dev/null | head -1)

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
#
# ── 头文件依赖（**必须显式写**）────────────────────────────────────────────
#   ⚠ cproc 没有 -MMD/-MD（不生成 .d），而 make 只比 .mo 与 .c 的时间戳。
#     少了 `$(HDRS)`，改 tm.h / threads.h / uart.h 之后 `make` 会报
#         make: Nothing to be done for 'all'.
#     hex **不重编** —— 而改的往往正是声明/宏，于是刷到板上的还是旧程序，
#     而且完全看不出哪里错（和 use_csr/Makefile 里 BUILD 那条坑同一类：
#     **make 看不见的输入变了**）。
#   ⚠ 依赖要挂在 **.asm 那条规则**上（重新跑 cproc/qbe 的那一步），不能只挂
#     .mo：只挂 .mo 的话 make 会拿**旧的 .asm** 重汇编一遍，改动照样进不了代码，
#     而且打印一堆命令、看起来像重编过了 —— 比不修更危险。
HDRS    := $(wildcard *.h)                    \
           $(wildcard $(ROOT)/devices/*.h)    \
           $(wildcard $(ROOT)/devices/*/*.h)  \
           $(wildcard $(STDLIB)/*.h)

$(BUILD)/%.mo: $(BUILD)/%.asm
	$(AS) -c -i $< -o $@

$(BUILD)/%.asm: %.c $(HDRS) Makefile | $(BUILD)
	$(CPROC) -emit-qbe $(INC) $(CFLAGS) $< -o $(BUILD)/$*.ssa
	$(QBE) -o $@ $(BUILD)/$*.ssa

# 手写汇编不 include 头文件；但 Makefile 改了（例如换 CFLAGS）也要重来。
$(AOBJ): $(ASMSRC) Makefile | $(BUILD)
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
	@test -n "$(DM_PORT)" || { \
	    echo "✗ 找不到 DM 口（$(SIPEED_DM)）。"; \
	    echo "  插好 SIPEED 调试器；或用 DM_PORT=/dev/ttyUSBn 指定。"; \
	    ls -l /dev/serial/by-id/ 2>/dev/null; exit 1; }
	@test -e "$(DM_PORT)" || { echo "✗ DM 口 $(DM_PORT) 不存在"; exit 1; }
	@echo "→ DM 口 $(DM_PORT)"
	python3 $(DBG) --prog $(HEX) --port $(DM_PORT) --secs 30

clean:
	rm -rf $(BUILD)
