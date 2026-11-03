# threads/use_csr/Makefile —— 照着 ../handwr/Makefile 改的；手写汇编走 AOBJS 列表
# （现在只有 tm_arch.asm 一支，但仍保留"多个 .asm"的写法）。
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
ASMSRC  := tm_arch.asm
PRIMARY := main.c

INC     := -I . -I $(ROOT)/devices/std-uart -I $(STDLIB)
CFLAGS  ?=

# ── DM（调试）口：按 by-id 解析，**不要写 /dev/ttyUSBn** ────────────────────
#   内核发 ttyUSB 号是按 USB 枚举顺序来的，换个插拔顺序/重启就会变。
#   2026-10-11 就踩到了：SIPEED 的那两个口从 {1,2} 挪到 {0,1}、
#   CH340 从 0 挪到 2 —— 于是原来写死的 `ttyUSB2` 从"DM 口"变成了
#   **用户串口（CH340）**。刷机时 DM 协议对着一个普通串口喊，永远没有应答，
#   现象是**板子一点输出都没有**，而且看起来就像"程序没跑起来"。
#   by-id 的名字带厂商/型号/接口号，不随枚举顺序变。
#   SIPEED 调试器 if01 才是 DM 口（if00 是另一路）；要覆盖就
#       make prog DM_PORT=/dev/ttyUSB1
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

# ── 头文件依赖（**必须显式写**）────────────────────────────────────────────
#   ⚠ cproc 没有 -MMD/-MD（不生成 .d），而 make 只比 .mo 与 .c 的时间戳。
#     少了这一段，改 tm.h / threads.h / uart.h 之后 `make` 会报
#         make: Nothing to be done for 'all'.
#     hex **不重编** —— 而改的往往正是声明/宏，于是刷到板上的还是旧程序，
#     而且完全看不出哪里错。这和本文件开头 BUILD 那条坑是同一类：
#     **make 看不见的输入变了**。
#     把会用到的 headers 都列上：宁可偶尔多重编一次，也不要静默用旧二进制。
#   ⚠ 依赖必须挂在 **.asm 那条规则**上（也就是重新跑 cproc/qbe 的那一步），
#     不能只挂在 .mo 上：只挂 .mo 的话 touch tm.h 会让 make 拿着**旧的 .asm**
#     重汇编一遍，头文件改动照样进不了代码 —— 而且它还会打印一堆命令，
#     看起来像是重编过了，比原来更危险。（`$(BUILD)/%.asm: %.c $(HDRS)`。）
#     手写汇编和 crt0 不 include 头文件，但 Makefile 改了（例如换 CFLAGS）
#     也要重来 —— 否则参数一变，make 照样"无事可做"。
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

# 手写汇编侧：源目录里的 %.asm -> build/%.mo
#   ⚠ 用**静态模式规则**（显式列出 $(AOBJS)），不要写成 `$(BUILD)/%.mo: %.asm`：
#     后者会和上面那条 `$(BUILD)/%.mo: $(BUILD)/%.asm` 撞在一起、由 make 挑；
#     handwr 只有一个 .asm 时用 `$(AOBJ): $(ASMSRC)` 没事，这里当初有两个
#     （tm_arch.asm + threads_arch.asm）就得写死。threads_arch.asm 已经并进
#     tm_th_init 删掉了，但规则保留 —— 以后再加 .asm 直接列进 ASMSRC 即可。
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
