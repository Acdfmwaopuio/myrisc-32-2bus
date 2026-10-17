# MyRISC-32（2-bus）

自研的 32 位**微码** CPU + SoC，跑在 Sipeed Tang Nano 20K（Gowin GW2A-LV18）上，
配套一套从 C 源码到比特流的自有工具链。

> 本机及其衍生设计永远不阻止所有者运行任何程序 —— 这是本项目的**第一原则**。
> 内容见 [`doc/no-tivoization.md`](doc/no-tivoization.md)。

## 这台机器是什么

| | |
|---|---|
| **CPU** | MyRISC-32：32 位、16 个通用寄存器、**微码**驱动（指令由微指令序列执行，不是硬布线译码）。自定义 ISA，见 `doc/OPCODES.md` |
| **总线** | 握手总线（`req_valid`/`req_ready`/`req_done`/`req_we`/`req_addr`/`req_wdata`/`req_rdata`），2 主（CPU + DMA）× 11 从 |
| **内存图** | RAM 48K：`block0` 16K（bootcode + 全局量 + 栈，CPU 独占）+ `data1-4` 各 8K（`0x4000`–`0xBFFF`，可配所有权，DMA 可达）。高 32K 是 MMIO（`0xFFFF_8000`–`0xFFFF_FFFF`）。低 32K（block0 + data1 + data2）落在 `r0` 的 16 位符号扩展立即数范围内，一条指令就能访问；data3/data4 需要用基址寄存器 |
| **外设** | 定时器、中断控制器、双串口（调试口 + 应用口 `uart_dev`）、8 位准双向 GPIO、DMA 引擎、总线控制寄存器 |
| **板子** | Tang Nano 20K，27MHz 直连 |
| **工具链** | `cproc` → `qbe`（自研 `myrisc32` 后端）→ 自研汇编器 / 链接器 → hex / bin |
| **引导** | `boot/bootloader.c`：从 TF 卡的 FAT32 里读 `MAIN.EXE`，搬到 `0x4000` 再跳过去 |

## 目录

| 目录 | 内容 |
|---|---|
| `rtl-design/` | RTL 主体：CPU、握手总线、北桥、宽 RAM、DMA、中断控制 |
| `devices/` | 外设 RTL（串口 / GPIO / 定时器 / FIFO）+ 裸机 C 库与示例程序 |
| `tops/` | 板级顶层、引脚约束、调试主机工具（`tops/dbg/dbg_host.py`） |
| `boot/` | bootloader 与载荷（`main.exe`）的生成与上板验证 |
| `tbs/` | 仿真测试平台 |
| `test-instr/autotest/` | RTL 回归（仿真） |
| `board-tests/` | 上板探针（需真板 + DBG 比特流；经 DM 下载程序、真跑 CPU 后读结果块判定） |
| `tools/assembler/` | 汇编器 / 链接器 / 反汇编器 |
| `tools/cproc-qbe-cc/` | C 工具链（vendored cproc/qbe + 自研 myrisc32 后端） |
| `tools/mcode_processor/` | 微码处理 |
| `data/` | 微码、opcode 入口表、上电缺省镜像 |
| `doc/` `agent/` | 设计文档 |
| `legacy/` `lab/` | 历史版本与实验件（不参与构建） |

## 文档

| 想了解 | 看 |
|---|---|
| 怎么干活、规矩是什么（**先读这个**） | `AGENTS.md` |
| 反 Tivo 化：第一原则与对衍生设计的要求 | `doc/no-tivoization.md` |
| 指令集 | `doc/OPCODES.md`、`doc/instruction-checklist.md` |
| 汇编语法 / ABI | `doc/assembly_syntax.md`、`doc/abi.md` |
| 内存图 / DMA 设计 | `doc/dma-design.md` |
| 握手总线协议 | `agent/握手总线协议.md` |
| 调试系统 | `doc/debug-system-design.md`、`doc/debug-system-mcu-bridge.md` |
| bootloader 与载荷（main.exe） | `boot/README.md` |
| 微码数据格式 | `data/README.md` |
| 上板探针怎么跑 / 哪些坑 | `board-tests/README.md` |
| 开发流程 | `doc/workflow.md` |

## 构建

见根 `Makefile` 与各子目录的 `Makefile`。**规范与限制写在 `AGENTS.md` 里**
（哪些命令不该擅自跑、回归怎么跑、提交怎么写），动手前请先读它。
