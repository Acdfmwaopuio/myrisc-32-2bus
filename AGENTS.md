# AGENTS.md —— 在本仓库里干活的 agent 必读

> 这份是**人**定的干活规矩，优先于 agent 自己的判断。
> 技术文档在 `doc/` 和 `agent/`（总线协议、DMA 设计、调试系统…）；这一份只讲"怎么干活"。
> 新来的 agent 请先读完这几十行再动手。

## 1. 不要擅自综合 —— 综合/布线的过程要由人自己看

**禁止**（除非人明确让你跑）：

- `make bit` / `make synth` / `make pnr` / `make pack` / `make all` / `make just_run` / `make flash`
- `make -C tops/* <上面任一目标>`
- 直接调 `yosys` / `nextpnr-himbaechel` / `gowin_pack` / `openFPGALoader`

**原因**：综合与布局布线的输出（fmax、critical path、布线 warning、资源占用）是**人**要
亲自看的判断依据。agent 跑一遍只会把那份输出淹掉，而且一次要几十秒到几十分钟 —— 人还得
重跑一遍。需要这些数据时，**把命令写给人，读他贴回来的输出**。

**允许**（不涉及综合，秒级）：

- `make check` / `make -C tops/*/check` —— 只做 iverilog **elaborate**，用来确认端口/连接写错没有
- 任何 iverilog / vvp 仿真、`make timer_tb` 这类组件测试

## 2. 不要反复跑大回归 —— 浪费时间

`test-instr/autotest/run_*.sh` 一共 15 套，整套跑下来好几分钟（其中 `run_breath` 还会去
重建 cproc/qbe 工具链）。**同一改动跑第二遍基本没有新信息。**

- 只跑**最小相关子集**，而且**一轮为限**。对应关系：
  | 动了什么 | 跑什么 |
  |---|---|
  | `regf.v` / `alu.v` / 微码 | `bash test-instr/autotest/run.sh`（19 条 I/R） |
  | `north_bridge_v2.v` / `bus_ctrl_reg.v` | `bash test-instr/autotest/run_owner.sh`（36 项） |
  | `devices/timers/*` | `make timer_tb`（24）/ `make timer_pair_tb`（12） |
  | `soc_v2.v` 的定时器接线 / MMIO | `bash test-instr/autotest/run_timer_cpu.sh`（12） |
  | `intr_ctrl.v` | `make intr_ctrl_tb`（20） |
  | `dma_ctrl.v` | `bash test-instr/autotest/run_dma.sh`（54） |
- 要跑**整套**回归：先说一声，或者干脆让人自己跑。
- 报告里必须写清"**我跑了什么、没跑什么**"，别让人误以为全绿。
- 已知：`run_breath` 一直是 FAIL，原因是 cproc/qbe 生成的 asm 里有 `未知指令 'g_spin_max'`
  —— 它在汇编那步就挂了、**根本走不到 RTL**，与 RTL 改动无关，不用去查。

## 3. 另外三条（这几轮踩过的）

1. **动手前先 `git status` 确认工作区干净**（人明确要求过）；实验性改动要能一眼 `git diff`
   出来，别和别的改动混在一起。
2. **提交信息写"为什么"**，不要只写"改了什么" —— 本仓库所有提交都是这个风格，注释也是。
3. **别拿 `tops/*/build/` 下落的 `.hex` 当程序源**：那是中间产物（`.gitignore` 掉了），
   拿它会踩"改了 .s/.c 却跑旧二进制"的坑。要当默认程序就指向 `.s` / `.c` 源。
   （`tops/dbg/Makefile` 的 `board_asm` 就是这么做的。）

## 4. 一条与人协作的约定

人经常自己跑综合/上板，agent 的输出要**便于他接着动手**：改动列清楚（文件 + 一行说明）、
结论写在前头、留下的中间产物（vcd / 日志）说清在哪、下一步给可直接复制的命令。
