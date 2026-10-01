# cputb-dbgr-v2 — 许可驱动调试器

## 设计思路

将 `initial` 块当主循环，Verilog 像脚本一样执行。不再有状态机、自由运转时钟、RSP 文件。

```
cat > /tmp/debugger.fifo           ← 用户终端直接输入
         ↓ (FIFO)
$fgets(cmd, fd) ← 阻塞等待        ← 如果无输入，啥都不跑
         ↓
$sscanf 解析 → 执行命令           ← 吐时钟/读寄存器/DUMP 等
         ↓
$display 到 stdout                ← 用户终端看到输出
```

### 核心差异 vs cputb-remote.v

| | cputb-remote.v (旧) | cputb-dbgr-v2 (新) |
|--|-------------------|----------------------|
| 时钟 | `always #5 clk = ~clk` 自由运转 | initial 块内 `#5 clk = ~clk` 许可驱动 |
| 控制流 | 4 状态状态机 (ST_INIT→WAIT→HALT↔RUN) | 单 initial 块串行执行 |
| 通信 | 命令 FIFO + RSP 文件 | 单 FIFO 输入，$display 输出 |
| 用户操作 | `python3 debug_cli.py` | `cat > /tmp/debugger.fifo` |
| 解析 | b0-b5 字节索引 | $sscanf 字符串解析（multi-token） |
| 断链 | 无 | $feof 检测 → 自动重连 |

## 文件清单

- `tb.v` — Verilog 测试平台（顶层模块 `cputb_dbgr`）
- `DESIGN.md` — 本文件

## FIFO 协议

**位置**: `/tmp/debugger.fifo`
**创建**: `mkfifo /tmp/debugger.fifo`

**输入**: ASCII 一行一条命令，`$sscanf` 解析（multi-token，非旧式 key=val）

**输出**: 全部通过 `$display` 输出到仿真 stdout

## 命令集

### 时钟 / 执行控制

| 命令 | 缩写 | 功能 |
|------|------|------|
| `cycle [N]` | `s [N]` | clk 运行 N 个完整周期（默认 1） |
| `exec [N]` | `n [N]` | 执行 N 条指令（默认 1）|
| `jmp 0xN / jmp N` | `j 0xN / j N` | force PC 控制信号 + 一个时钟周期跳转 |
| `run` | `r` | 执行到断点 / 无限 |
| `reset` | `rs` | 复位 CPU |

`cycle/s` 和 `exec/n` 不带参数时默认 N=1，与标准调试器习惯一致（`s` 单步时钟，`n` 步过指令）。

`jmp` 用于跳到任意地址。通过 `force` 驱动 pcptr 的 `fw_en/abs_addr/branch_sign/branch_offset` 信号，借 CPU 自身的 PC 更新路径完成跳转，然后 `release` 恢复。跳转后同步重置微码状态机（`mc.step=0, mc.opcode=0`）和指令寄存器（`ir.instruct_out=0`），迫使 CPU 从新 PC 重新 fetch 指令。

### 寄存器 / 内存

| 命令 | 缩写 | 功能 |
|------|------|------|
| `dump reg` | `d r` | 显示所有 r0–r15 |
| `dump reg N` | `d r N` | 显示单寄存器 rN |
| `dump mem addr [cnt]` | `d m addr [cnt]` | 显示 cnt 个字从 addr 起 |
| `write reg idx val` | `w r idx val` | 写 rN = val |
| `write mem addr val` | `w m addr val` | 写 mem[addr] = val |

`val` 支持十进制和 `0x` 前缀十六进制。`write mem` 支持混写（地址十进制 + 值 `0x` 前缀），尝试顺序：
1. `0x%h 0x%h` — 双十六进（`w m 0x10 0xdead`）
2. `%d 0x%h` — 地址十进 + 值 `0x`（`w m 0 0x42`）
3. `%d %d` — 全十进（`w m 8 100`）

### 断点

| 命令 | 缩写 | 功能 |
|------|------|------|
| `break set N` | `b s N` | PC 到达 N 时暂停 |
| `break list` | `b l` | 列出所有断点 |
| `break del N` | `b d N` | 删除断点 N |

断点通过 **范围匹配** 检测（`soc.cu.pc.pointing <= bp[bi]`），在 run 命令的时钟循环中每周期检查。

最多 8 个断点（`bp[0:7]`）。删除后后续断点平移（`bp[i] = bp[i+1]`）。

### 杂项

| 命令 | 缩写 | 功能 |
|------|------|------|
| `help` | `h` | 打印帮助 |
| `quit` | `q` | `$finish` 结束仿真 |

### 完整缩写索引

| 缩写 | 完整命令 |
|------|---------|
| `s [N]` | `cycle [N]` |
| `n [N]` | `exec [N]` |
| `j 0xN` | `jmp 0xN` |
| `r` | `run` |
| `rs` | `reset` |
| `d r [N]` | `dump reg [N]` |
| `d m addr [cnt]` | `dump mem addr [cnt]` |
| `w r idx val` | `write reg idx val` |
| `w m addr val` | `write mem addr val` |
| `b s N` | `break set N` |
| `b l` | `break list` |
| `b d N` | `break del N` |
| `h` | `help` |
| `q` | `quit` |

## 指令检测机制

每条指令的边界由 **prtf 上升沿** 标记：

```verilog
wire prtf = soc.cu.req_ready && soc.cu.mc.step == 0 && soc.cu.mc.opcode != 0;
```

`exec=N` 执行逻辑：

```
prtf_prev = 0
count = 0
while (count < N):
    吐一个时钟周期 (#5 clk=1 → #0 settle → #5 clk=0)
    if (prtf && !prtf_prev):
        count++    ← 一条指令完成
    prtf_prev = prtf
```

对于 `run` 命令（无限模式）：

```
hit = 0
cycle_count = 0
while (!$feof(fd) && !hit && cycle_count < MAX_CYCLES):
    吐一个时钟周期
    采样 prtf 是否上升沿
    cycle_count++
    for (bi = 0; bi < bp_cnt && !hit; bi = bi + 1):
        if (soc.cu.pc.pointing <= bp[bi]): hit = 1
```

## 解析机制

### Multi-token 格式

所有命令使用 `$sscanf(line, "%s ...", tok1, ...)` 解析。`tok1` 匹配顶层 `case`，`tok2` 匹配二级 `case`（`dump`、`write`、`break`）。

旧式 `key=val` 格式已废弃。

### Hex 解析

支持两种数值输入方式：
1. `0x` 前缀：`jmp 0x20` → `$sscanf("%s 0x%h")` → `val = 0x20`
2. 纯十进制：`jmp 32` → `$sscanf("%s %d")` → `val = 32`

两阶 fallback（`jmp`、`write reg`、`write mem` 等）：
```
尝试 0x前缀 hex → 失败则尝试 decimal
```

`write mem` 因地址和值都可能独立 hex/decimal，做了三阶尝试。

### 单字母缩写

顶层命令和二级子命令均支持单字母缩写，通过 Verilog 的多标签 case 条目实现：

```verilog
case (tok1)
  "cycle", "s": begin ... end     // s = step
  "exec", "n": begin ... end      // n = next
  "run", "r": begin ... end       // r = run
  "reset", "rs": begin ... end    // rs = reset
  "jmp", "j": begin ... end       // j = jump
  "dump", "d": begin ... end      // d = dump
  "write", "w": begin ... end     // w = write
  "break", "b": begin ... end     // b = break
  "help", "h": begin ... end      // h = help
  "quit", "q": begin ... end      // q = quit
endcase
```

二级缩写在 `case(tok2)` 内同样处理。

关键：`r` 在顶层解析为 `run`，在 `dump`/`write` 中解析为 `reg`——不冲突，因为位于不同 `case` 上下文。

## virt_term

tb.v 实例化了虚拟 USART 终端，连接到 SoC 的 USART1：

```verilog
virt_term #(.OUT_FN("output_pipe"), .IN_FN("input_pipe")) vt(
  .clk(vt_clk),
  .rst(rst),
  .rxd(soc.uart1_tx),   // 接收 SoC 发出的 TX
  .txd(soc.uart1_rx)    // 向 SoC 发送 RX
);
```

虚拟终端用 `uart_dev` 的 `baud_clk`（周期 = 位周期）当位时钟，直接层次引用
`soc.uc1.baud_clk` —— SoC **没有**为它开端口（旧的 `usart1_clkout` 已彻底删除）。
（旧 usart 那个 `usart1_clkin` 输入也已经随实现一起删掉了。）

## 自动重连

```verilog
while (1) begin
    fd = $fopen("/tmp/debugger.fifo", "r");     // 阻塞等写端
    while (!$feof(fd)) begin
        ret = $fgets(line, fd);                  // 阻塞等数据
        if (ret) process_command();
    end
    $fclose(fd);                                  // 写端断连
end                                               // 回到 $fopen 等下次连接
```

`Ctrl+D` 或 `cat` 结束时关闭 FIFO 写端 → `$feof` 触发 → 关闭 fd → 重入 `$fopen` 等待下一次连接。

## 注意事项

### 微码初始化期间的 prtf

CPU 启动后的第一个微码阶段 microcode init（opcode=0）prtf 不会触发。exec=N 需要实现**超时保护**防止无限循环。

方案：`MAX_INST_TIMEOUT = 100000` 周期上限。

### clk 驱动冲突

**绝对不能允许 `always #5 clk = ~clk` 存在**。clk 只能从 initial 块里 drive。

### delta 延时

`#5 clk = 1;` 之后，CPU 的 `always @(posedge clk)` NBA 在**同一时间步末尾**生效。需用 `#0` 等一个 delta 让组合逻辑稳定后再采样 prtf。

```verilog
#5 clk = ~clk;
#0;  // ← 必须，等待 NBA 传播
// 在此采样 prtf
```

### Icarus 12.0 限制

- **不支持 `break` 在循环中** — 使用 flag 变量 + `while` 替代
- **不支持 `return` 在 task 中** — 使用 `done` flag
- **`$sscanf` 返回值必须捕获** — 否则产生 "Calling system function as a task" 警告
- **`$readmemh` 错误 → stderr**，`$display` → stdout

### RTL / 微码红线

RTL（`cpu_main.v`、`mcode_ctrl_v2.v` 等）和微码未经明确授权**绝对不修改**。调试器只能通过 FIFO 接口交互。

### 依赖

- `-D test` 编译 flag（`mcode_ctrl_v2.v:53` `ifdef test` 包裹的微码初始化）
- `-g2012` 编译 flag（`+: ` part-select 语法、多标签 case 条目）
- VVP 必须在项目目录（`/home/user/srcs/myrisc-32`）运行（`$readmemh` 需要 `./data/ram_init.hex`）
