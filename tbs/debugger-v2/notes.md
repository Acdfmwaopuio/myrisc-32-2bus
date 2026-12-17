# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tbs/debugger-v2/tb.v`

### 原第 1–18 行

> cputb-dbgr-v2 — 许可驱动的 MyRISC-32 调试器
>
> 基于 testclk 设计模式：
> 1. 时钟由许可驱动（cycle=N / exec=N）
> 2. initial 块串行执行（无状态机）
> 3. $fgets 阻塞 → $sscanf 解析 → 吐时钟 → $display 输出
> 4. $feof 检测写端断开 → 自动重连
>
> 用户只需要:
> $ cat > /tmp/debugger.fifo
> > cycle=5
> > exec=3
> > dump reg
> > ^D (断连)
>
> 所有输出走 $display 到 stdout。

### 原第 280–287 行

> FIFO 主循环
>
> 三层阻塞，零轮询：
> 1. $fopen  → 阻塞等写端连接
> 2. $fgets  → 阻塞等命令到达
> 3. $feof   → 写端断开后返回 1，自动重连

