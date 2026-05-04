// TEST: bge/ble basic assembly and label offset
bge t0, t1, @target1
ble a0, a1, @target2
addi a0, zero, 0
target1:
target2:
// TEST_END
// EXPECT: opcode 0x25 for bge, 0x26 for ble
// bge: 25 80 49 08  (offset = target1 - pc = 0x10 - 0x08 = 8)
// ble: 26 50 46 04  (offset = target2 - pc = 0x18 - 0x14 = 4)