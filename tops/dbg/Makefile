
ROOT := ../..
.DEFAULT_GOAL := bit

top_src := pico_dbg_top.v
cst     := dbg.cst
out_tag := pico_dbg

# 本板卡要 DM，所以把 dbg_srcs 并进来。
# 用递归变量（= 而不是 :=）：dbg_srcs 是在 include 进来的根 Makefile 里定义的，
# 立即展开会拿到空值。
board_extra_srcs = $(dbg_srcs)

# ⚠ 指**源码**，不是 `build/flow.hex` 那种落盘的产物：后者是 build/ 下的中间产物
#   （.gitignore 掉了），拿它当默认程序会踩"改了源码却跑旧二进制"的老坑。先前那份
#   flow.hex 与 led_flow.s 的汇编结果**逐字节相同**，所以换成源码不改变上电行为。
board_asm := $(ROOT)/tops/dbg/prog/led_flow.s


bus_pipe_flag ?= -D BUS_PIPE

ifeq ($(filter full,$(MAKECMDGOALS)),full)
override user_flags += -D USE_MULDIV -D USE_USART $(bus_pipe_flag)
endif

mkboot_src  ?= $(ROOT)/boot/bootloader.c
mkboot_hex  ?= $(ROOT)/boot/build/bootloader.hex
mkboot_defs ?= -D BOOT_SD_NATIVE
ifeq ($(filter full,$(MAKECMDGOALS)),full)
  prog := $(mkboot_hex)
endif

extra_flags := -D DBG $(user_flags)

include $(ROOT)/Makefile

# `make full` 落地到默认那条 bit 链（综合 -> 布线 -> 打包）。
# ⚠ `make full check` 会连综合一起做（full 依赖 bit）；只想语法检查请用
#   `make check user_flags="-D USE_MULDIV -D USE_USART"`。
.PHONY: full
full: bit

FLAG_TAG   := $(shell printf '%s' '$(extra_flags)' | md5sum | cut -c1-8)
FLAG_STAMP := $(BUILD_DIR)/.flags.$(FLAG_TAG)
$(FLAG_STAMP):
	@mkdir -p $(BUILD_DIR)
	@printf '%s\n' '$(extra_flags)' > $@
$(synth_file): $(FLAG_STAMP)

MKBOOT_SRCS := $(mkboot_src) $(ROOT)/boot/mkboot.sh \
  $(wildcard $(ROOT)/devices/sd-spi/*.h) $(wildcard $(ROOT)/devices/soft-spi/*.h) \
  $(wildcard $(ROOT)/devices/sd-native/*.h) \
  $(ROOT)/devices/std-uart/uart.h \
  $(ROOT)/devices/dbg-con/dbg_con.s \
  $(ROOT)/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s

.PHONY: FORCE
FORCE:
$(mkboot_hex): FORCE $(MKBOOT_SRCS) $(assembler) $(QBE)
	@mkdir -p $(dir $@)
	MKBOOT_DEFS='$(mkboot_defs)' bash $(ROOT)/boot/mkboot.sh $(mkboot_src) $@.new
	@if cmp -s $@.new $@; then rm -f $@.new; else mv $@.new $@; fi

