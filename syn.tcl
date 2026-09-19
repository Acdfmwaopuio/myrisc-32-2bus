read_verilog instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v regf.v mcode_ctrl_v2.v soc.v devices/usart/fifo_32B.v devices/usart/usart-controller.v devices/usart/usart-rx.v devices/usart/usart-tx.v intr_ctrl.v north_bridge.v alu.v div32.v mul32.v handshake_bus_ram_64K.v virt_sram.v;
synth_gowin;
write_json /tmp/syn.json;
