// TEST: bge/ble basic assembly and label offset
bge t0, t1, @target1
ble a0, a1, @target2
addi a0, zero, 0
target1:
target2: