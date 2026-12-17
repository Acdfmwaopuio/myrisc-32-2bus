#!/usr/bin/env bash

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
  # 设备（devices/ 下）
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
