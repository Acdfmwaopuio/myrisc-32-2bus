# board-tests —— 上板探针（真板子 + DBG 比特流）

这里放的是**上板**测试，不是仿真回归 —— 仿真回归在
[`test-instr/autotest/`](../test-instr/autotest/)。

每支探针都是同一个套路：主机经 **DM（调试模块）串口**把程序下载到 RAM `0x0` →
让 **CPU 真跑** → 主机 `HALT` 后用 `LB`/`rd32` 读回 RAM 里的结果块判定。
判定只认结果块，不需要看波形，也不需要重新综合（换程序不重综合）。

## 前置条件

1. 板上跑的是 `tops/dbg` 出的 **DBG 比特流**（`make -C tops/dbg full ...`），
   DM 串口已接上（SIPEED USB Debugger 的 `if01`，115200）。
   ⚠ `tops/dbg` 的 Makefile 规定综合/布线/打包/烧写由**人**自己跑，见 `AGENTS.md` §1。
2. Python 依赖 `pyserial`；C 探针还需要 C 工具链（`tools/cproc-qbe-cc` 与
   `tools/assembler` 已编译好，`tops/dbg/dbg_host.py` 会自动找）。

## 怎么跑

```bash
python3 board-tests/board_memmap.py       # 内存图：data1-4 的 8K 深度 / 译码 / 0xC000 洞
python3 board-tests/board_dma_cnt.py      # DMA +0x1C CNT（LEN=0 清零、续跑、PERR）
python3 board-tests/board_intr.py         # intr_ctrl / iret（isr_entry 打拍版）
python3 board-tests/board_dma_e2e.py      # 仓库自带 dma_e2e.c 的上板版（data1→data4）
```

- `--port /dev/ttyUSB2` 可指定 DM 串口，默认按 `by-id` 自动找。
- 退出码 `0` = 全过；每支最后打一行 `==== N PASS / M FAIL ====`。
- 中间产物（`.hex/.asm/.ssa`）在 `/tmp/myrisc-board-tests/`，不入库。

| 文件 | 覆盖什么 |
|---|---|
| `board_memmap.py` / `.c` | data1–data4 每台**整 2048 字**填 `(tag<<24)\|i` 再逐字读回（抓"深度还是 1024"和"四台互相别名"）；CPU 跑完后再用 DM 读同样地址交叉核对；每台末字字节写；`0xC000` 起必须是 `BAD_ADDR` |
| `board_dma_cnt.py` / `.c` | `+0x1C` CNT：LEN=8 后为 7（末笔不自增）、LEN=0 空搬运清零、运行期采样单调、按 CNT 续跑 1000 字、写 CNT 被忽略、PERR=0。源/目标是 data1→data2 两台，结果块在 data3 |
| `board_intr.py` / `.asm` | 9 次软触发中断：入口向量、iret 返回地址精确、`iret_addr` 同拍捕获（差 ±4 会缺号/重号） |
| `board_dma_e2e.py` | 直接跑 [`test-instr/autotest/dma_e2e.c`](../test-instr/autotest/dma_e2e.c)（与仿真**同一份源码、同一套判据**）：故意违规的 PERR 语义 + data1(`0x4000`)→data4(`0xA000`) 搬 64 字 + 等待期间 CPU 不停摆 |

## 坑（都是这几轮踩过的）

- **下载会覆盖 `0x0` 的上电程序（bootloader）**。要回到"插卡即跑"：重新上电 / 重下比特流。
- **CPU `RESET` 不复位外设**：DMA `STAT`、`PERR` 这些寄存器会跨一次 run 残留。
  仿真里"上电为 0"的假设在板上不成立 —— `board_dma_e2e.py` 跑前先写 `STAT=6`
  清掉 done/err（W1C），否则"违规后 STAT"会比期望多一位 `done`。自己写新探针时注意。
- **结果块地址按新内存图选**：block0（`0x1000`/`0x3E00`/`0x3F00`）或 data3（`0x9F00`）。
  旧图常把结果放 `0x7F00`，**新图那是 data2**，DMA 占用期间 CPU 写不进去。
- **`li` 只有 16 位立即数**：`0xA000` 这类地址在汇编里要用 `lui`（C 由后端自动拆）。
- 探针程序里往 block0 写结果时别和栈撞：`sp = 0x4000` 往下长，结果块放 `0x3E00`/`0x3F00`
  只在栈很浅（无深调用/无大局部数组）时安全。
