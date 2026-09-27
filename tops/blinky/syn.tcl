# blinky 板级综合脚本
#
# 在 tops/blinky/ 目录内执行 make，由根 Makefile 的 synth 规则调用：
#     yosys $(extra_flags) -s syn.tcl
#
# 注意：yosys 按「执行 make 的目录」(cwd) 解析 read_verilog 的相对路径，
#       不看本脚本所在目录，因此这里用 ../../ 指回仓库根。
# 另：mcode_ctrl_v2.v 的 $readmemh("./data/...") 由 yosys 在 cwd 和源码所在
#     目录里查找，-I 对它无效；这里靠 rtl-design/data -> ../data 符号链接命中。

read_verilog -I ../../rtl-design \
  ../../rtl-design/instruction_decoder.v \
  ../../rtl-design/pcptr.v \
  ../../rtl-design/cpu_2bus_ver.v \
  ../../rtl-design/instr_reg.v \
  ../../rtl-design/regf.v \
  ../../rtl-design/mcode_ctrl_v2.v \
  ../../rtl-design/soc.v \
  ../../rtl-design/intr_ctrl.v \
  ../../rtl-design/north_bridge.v \
  ../../devices/usart/fifo_32B.v \
  ../../devices/usart/usart-controller.v \
  ../../devices/usart/usart-rx.v \
  ../../devices/usart/usart-tx.v \
  ../../rtl-design/alu.v \
  ../../rtl-design/div32.v \
  ../../rtl-design/mul32.v \
  ../../rtl-design/handshake_bus_ram_64K.v \
  ../../rtl-design/virt_sram.v \
  pico_top.v
synth_gowin -family gw2a -top pico_top
write_json build/pico_syn.json
