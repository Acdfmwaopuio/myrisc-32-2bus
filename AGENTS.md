# AGENTS.md —— 在本仓库里干活的 agent 必读

> 这份是** __user **定的干活规矩，优先于 agent 自己的判断。
> 技术文档在 `doc/` 和 `agent/`（总线协议、DMA 设计、调试系统…）；这一份只讲"怎么干活"。
> 新来的 agent 请先读完这几十行再动手。

## 1. 不要擅自综合 —— 综合/布线的过程要由 __user 自己看

> ⚠ **铁律： __user 没有明确说"你可以跑"，一次都不要跑。** 这条高于本文件其它所有条目。
>
> **什么算授权**：只看字面，不看你的推断。
>
> - ✅ 算授权："你现在跑一下 `make pnr`" / "你可以综合" / "跑吧"
> - ❌ **不算**授权："看看 pnr 的问题" / "排查一下这个报错" / 直接贴一段 nextpnr
>   或 yosys 的输出 / "花时间太多了" / "能不能解决" / "试试这个参数"
>
> 上面后几种情况，正确动作**只有一个**：**读 __user 已经跑出来的产物**（`$(BUILD_DIR)/*_build.log`、
> 综合 json、上板日志），在日志层面分析，给出判断和**可直接复制的命令**让 __user 执行。
> **"诊断 / 验证 / 对照实验"都不是例外** —— agent 不允许为了让结论"有数据支撑"而
> 自己跑一遍构建。
>
> **事故记录（2026-10-18）**： __user 贴了一条 pnr 放置失败日志并问"看看 pnr 的问题"，
> agent 据此自行重跑 PnR 两次（其中一次放大 `--placer-heap-cell-placement-timeout`），
> 造成约 **14 分钟**时间损失；第二次还因为外层包了 `timeout 900`（`timeout` 收到
> 信号会把 TERM 转发给 `make`），routing 跑到 **56000/58863** 时被杀，json/bit
> 一个都没留下。两条教训：
> ① **"看看" ≠ "让你跑"**；② 长构建任务**禁止**外包 `timeout` 这类会转发信号的壳，
> 也不要去 kill 它的父进程（会把整条链一起带走）。

**禁止**（除非 __user 明确让你跑）：

- `make bit` / `make synth` / `make pnr` / `make pack` / `make all` / `make full` /
  `make just_run` / `make flash`
- `make -C tops/* <上面任一目标>`
- 直接调 `yosys` / `nextpnr-himbaechel` / `gowin_pack` / `openFPGALoader`，以及任何
  `bash -c "source .../oss-cad-suite/environment; <上面任一工具>"` 的等价写法
- 以"调试 / 验证 / 对照 / 拿数据"为理由跑上面任何一条 —— **这不是例外**

**原因**：综合与布局布线的输出（fmax、critical path、布线 warning、资源占用）是** __user **要
亲自看的判断依据。agent 跑一遍只会把那份输出淹掉，而且一次要几十秒到几十分钟 ——  __user 还得
重跑一遍。**需要新数据时，把命令写给 __user ，读他贴回来的输出。**

**允许**（不涉及综合）：

- **只读** __user 已经跑出来的构建产物：`$(BUILD_DIR)/*_build.log`、`*_syn.json`、上板日志；
  用 `python3` 解析 json 取资源/时序数字不算"跑综合"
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
- 要跑**整套**回归：先说一声，或者干脆让 __user 自己跑。
- 报告里必须写清"**我跑了什么、没跑什么**"，别让 __user 误以为全绿。
- 已知：`run_breath` 一直是 FAIL，原因是 cproc/qbe 生成的 asm 里有 `未知指令 'g_spin_max'`
  —— 它在汇编那步就挂了、**根本走不到 RTL**，与 RTL 改动无关，不用去查。

## 3. 另外三条（这几轮踩过的）

1. **动手前先 `git status` 确认工作区干净**（ __user 明确要求过）；实验性改动要能一眼 `git diff`
   出来，别和别的改动混在一起。
2. **提交信息写"为什么"**，不要只写"改了什么" —— 本仓库所有提交都是这个风格，注释也是。
3. **别拿 `tops/*/build/` 下落的 `.hex` 当程序源**：那是中间产物（`.gitignore` 掉了），
   拿它会踩"改了 .s/.c 却跑旧二进制"的坑。要当默认程序就指向 `.s` / `.c` 源。
   （`tops/dbg/Makefile` 的 `board_asm` 就是这么做的。）

## 4. 一条与 __user 协作的约定

 __user 经常自己跑综合/上板，agent 的输出要**便于他接着动手**：改动列清楚（文件 + 一行说明）、
结论写在前头、留下的中间产物（vcd / 日志）说清在哪、下一步给可直接复制的命令。
