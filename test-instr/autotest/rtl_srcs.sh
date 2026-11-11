#!/usr/bin/env bash
#=============================================================================
# rtl_srcs.sh -- CPU 级 autotest 共用的 RTL 源文件清单（**唯一一份真相**）
#
# 为什么要有这个文件
# ------------------
#   这份清单原来在 11 个 run_*.sh 里**逐字抄了 11 遍**。于是 gpio_reg.v 从
#   rtl-design/ 移到 devices/ 的那一刻，11 个 runner 一起挂，而报错只是
#   iverilog 的 "No such file or directory"（指不到"清单抄了 11 份"这个根因）。
#   现在只有这一份：挪文件 / 改内存图只需要改这里。
#   （根 Makefile 的 rtl_srcs 是另一份 —— 那份给板级构建/综合用，含板级顶层与
#   仿真专用模型；这份只给 CPU 级 tb 用，见下面的差异说明。两边改动要一起看。）
#
# 与根 Makefile 的 rtl_srcs 差在哪
# --------------------------------
#   * **不含** devices/std-uart/*、devices/fifo/*、devices/virt-usart-term/*：
#     soc_v2.v 只在 `ifdef USE_USART` / `ifdef DBG` 时才例化它们，而这些 runner
#     都不定义那两个宏。哪天某个 runner 要用片上串口，自己把文件追加到
#     `srcs` 里（参考 run_uart.sh），**不要**把宏打开半截。
#   * 不含板级顶层、不含 testbench。
#
# 用法（runner 里，$ROOT 必须先算好）
# -----------------------------------
#   . "$DIR/rtl_srcs.sh"                  # 定义数组 RTL_SRCS
#   iverilog ... "${RTL_SRCS[@]}"
#
# 路径全是绝对路径（用 $ROOT 拼），所以不依赖 runner 的当前目录。
#=============================================================================

RTL_SRCS=(
  "$ROOT/rtl-design/instruction_decoder.v"
  "$ROOT/rtl-design/pcptr.v"
  "$ROOT/rtl-design/cpu_2bus_ver.v"
  "$ROOT/rtl-design/instr_reg.v"
  # 取指预取引擎（2026-11）：CPU 的取指公操作改成"等缓冲 + 搬 IR"，见该文件头
  "$ROOT/rtl-design/instr_prefetch.v"
  "$ROOT/rtl-design/rf_ram_2r1w.v"
  "$ROOT/rtl-design/regf.v"
  "$ROOT/rtl-design/mcode_ctrl_v2.v"
  "$ROOT/rtl-design/soc_v2.v"
  "$ROOT/rtl-design/intr_ctrl.v"
  # 中断源 -> 16 位中断线的接线表（2026-11：16 源、一位一个源、无 OR）
  "$ROOT/rtl-design/irq_map.v"
  "$ROOT/rtl-design/north_bridge_v2.v"
  "$ROOT/rtl-design/bus_ctrl_reg.v"
  "$ROOT/rtl-design/dma_ctrl.v"
  "$ROOT/rtl-design/alu.v"
  "$ROOT/rtl-design/div32.v"
  "$ROOT/rtl-design/mul32.v"
  # 总线寄存器片。板级默认开（`make -C tops/dbg full` 带 -D BUS_PIPE），
  # 但这里的 CPU 级 runner 默认**不带**它 —— 要按板级配置跑就加
  #   EXTRA_DEFS="-D BUS_PIPE" bash test-instr/autotest/run_xxx.sh
  "$ROOT/rtl-design/bus_reg_slice.v"
  "$ROOT/rtl-design/wide_ram.v"
  "$ROOT/rtl-design/ram_win_adapter.v"
  # ---- 设备（devices/ 下）----
  "$ROOT/devices/gpio_reg.v"
  # 定时器/计数器：两个通道共用一个设备端口（soc_v2.v 的 d10）
  "$ROOT/devices/timers/hsbus_timer.v"
  "$ROOT/devices/timers/hsbus_timer_pair.v"
  # SDRAM 设备（soc_v2.v 例化；sdr_model.v 是**仿真专用**颗粒模型，不进这里 ——
  # 需要它的用例自己把那一个文件追加进 iverilog 命令行，见 run_sdram.sh）
  "$ROOT/devices/sdram/sdram_32b.v"
  "$ROOT/devices/sdram/hsb_sdram.v"
  "$ROOT/devices/sdram/hsb_sdram_cfg.v"
  "$ROOT/devices/sdram/hsb_sdram_win.v"
  "$ROOT/devices/sdram/sdram_dev.v"
)
