	// jal 调用/返回 测试 —— 专门验 jal 的**返回地址回写**
	//
	// 背景：2F-jal 的写回字曾经丢掉整个 abus_sel 字段（微码源里用了不存在的宏
	//       `abus_sel_dtmp`，预处理器不展开也不报错），于是 `jal rd, ...` 写回的
	//       返回地址恒为 0。函数调用因此直接坏掉；但仓库里所有程序都只用
	//       `jal zero` 当跳转（往 r0 写 0 没有副作用），所以这个 bug 在现有测试里
	//       结构上就看不见。源在 6825dc1 修好了，产物却一直没重编（提交信息里
	//       写着"微码待重编"）。
	//
	// 本程序把三件事分别记进 RAM 的观察窗口，让主机（或仿真 tb）读回来判定：
	//   0x1000 = r1      期望 0x00000008   jal 存下来的返回地址
	//   0x1004 = 0x11    期望 0x11         执行流真的回到了调用点的下一条
	//   0x1008 = 0x22    期望 0x22         被调函数真的执行了
	//
	// 返回地址坏掉（r1 = 0）时的现象：函数照样执行（0x1008 = 0x22），但
	// `jalr zero, r1, 0` 会跳回 0 从头重启，于是 **0x1004 永远不会被写** ——
	// 这一条是二值判据，不用管时序也能判。
	//
	// 汇编（仿真与板上共用同一份 .s）：
	//   tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/jal_call.s \
	//        -o /tmp/main.hex -f hex      # 仿真：virt_sram 就是读 /tmp/main.hex
	//   python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/jal_call.s --secs 2
	//
	// 注意：汇编器里 sw 是 `sw <数据rs2>, imm(<基址rs1>)`（括号里是基址）

	.org 0x00
start:
	addi r11, r0, 0x1000      // r11 = 0x0000_1000（观察窗口，在程序区之外）
	jal  r1, r0, @func        // 调用；r1 应该是 0x00000008（本条指令地址 + 4）

after:
	addi r2, r0, 0x11         // "回来了"
	sw   r2, 4(r11)           // mem[0x1004] = 0x11

here:
	jal  zero, r0, @here      // 停在这：死循环，不再往下走（不写任何内存）

func:
	addi r3, r0, 0x22         // "函数执行了"
	sw   r3, 8(r11)           // mem[0x1008] = 0x22
	sw   r1, 0(r11)           // mem[0x1000] = r1（jal 存下来的返回地址）
	jalr zero, r1, 0          // 用 jal 存下的返回地址返回
