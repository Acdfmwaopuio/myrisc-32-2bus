# cputb-debugger-v2 — 许可驱动调试器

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

| | cputb-remote.v (旧) | cputb-debugger-v2 (新) |
|--|-------------------|----------------------|
| 时钟 | `always #5 clk = ~clk` 自由运转 | initial 块内 `#5 clk = ~clk` 许可驱动 |
| 控制流 | 4 状态状态机 (ST_INIT→WAIT→HALT↔RUN) | 单 initial 块串行执行 |
| 通信 | 命令 FIFO + RSP 文件 | 单 FIFO 输入，$display 输出 |
| 用户操作 | python3 debug_cli.py | `cat > /tmp/debugger.fifo` |
| 解析 | b0-b5 字节索引 | $sscanf 字符串解析 |
| 断链 | 无 | $feof 检测 → 自动重连 |

## 文件清单

- `tb.v` — Verilog 测试平台（顶层模块 `cputb_dbgr`）
- `DESIGN.md` — 本文件

## FIFO 协议

**位置**: `/tmp/debugger.fifo`

**输入**: ASCII 一行一条命令，`$sscanf` 解析

**输出**: 全部通过 `$display` 输出到仿真 stdout

## 命令集

### 时钟 / 执行控制

| 命令 | 功能 |
|------|------|
| `cycle=N` | clk 运行 N 个完整周期（翻转 2N 次） |
| `exec=N` | 执行 N 条指令（等待 N 次 prtf 上升沿） |
| `jmp to=N` | 执行直到 PC == N（十进制） |
| `jmp to=0xN` | 执行直到 PC == N（十六进制） |
| `run` | 无限执行 |

### 寄存器 / 内存

| 命令 | 功能 |
|------|------|
| `dump reg` | 显示所有 r0–r15 |
| `dump reg idx=N` | 显示单寄存器 rN |
| `dump mem addr=N cnt=M` | 显示 M 个字（4 字节）从 addr 起 |
| `write reg idx=N val=M` | 写 rN = M |
| `write mem addr=N val=M` | 写 mem[addr] = M |

### 断点

| 命令 | 功能 |
|------|------|
| `break set N` | PC 到达 N 时暂停 |
| `break list` | 列出所有断点 |
| `break del N` | 删除断点 N |

### 杂项

| 命令 | 功能 |
|------|------|
| `reset` | 复位 CPU（rst=1 脉冲） |
| `help` | 打印帮助 |
| `quit` 或 Ctrl+D | 关闭 FIFO 写端 → $feof → 重连；或 $finish |

## 指令检测机制

每条指令的边界由 **prtf 上升沿** 标记：

```verilog
// prtf 在 CPU 完成一条指令的微码最后一步时置 1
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

对于 `run` 命令（无限模式），使用 `$feof` 作为终止条件：

```
while (!$feof(fd)):
    吐一个时钟周期
    采样 prtf 是否上升沿
    检查断点匹配
    if (breakpoint_hit): break
```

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

## 待考虑的问题

### 微码初始化期间的 prtf

CPU 启动后的第一个微码阶段 microcode init (opcode=0)，prtf 不会触发。exec=N 需要实现**超时保护**，防止无限循环。

方案：`max_cycles = N * 100 + 5000` 上限。超过此周期数未收到 N 个 prtf 即报超时。

### clk 驱动冲突

绝对不能让 `always #5 clk = ~clk` 存在。clk 只能从 initial 块里 drive。

### delta 延时

`#5 clk = 1;` 之后，CPU 的 `always @(posedge clk)` NBA 在**同一时间步末尾**生效。需用 `#0` 等一个 delta 让组合逻辑稳定后再采样 prtf。

```verilog
#5 clk = ~clk;
#0;  // ← 必须，等待 NBA 传播
// 在此采样 prtf
```
