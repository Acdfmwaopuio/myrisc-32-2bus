# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `threads/handwr/Makefile`

### 原第 38–44 行

> build/*.asm 是 `%.c -> %.asm -> %.mo` 这条链的**中间产物**。GNU make 默认会在
> 用完它们之后（包括构建失败收尾时）自己删掉，输出里就会冒出一行
> rm build/threads.asm build/main.asm
> 看着像 Makefile 里写了 rm —— 其实没有，是 make 的中间文件清理。
> 加这个**空的** .SECONDARY 就是关掉它：所有目标都不再算中间产物，
> .asm 会留在 build/ 里给你看（查生成的汇编时很需要）。
> ⚠ 真正会删文件的只有 clean 里的 `rm -rf $(BUILD)`，那个要你自己敲 `make clean` 才跑。

### 原第 54–67 行

> ⚠ qbe **不再**插 crt0（以前在"每次调用的第一个函数"前面插一份带 .globl
> _start 的桩，三个 .c 就会撞出三份 _start）。现在 crt0 就是一份普通汇编，
> 由**要出可执行文件的那一步**当输入传进去 —— 也就是下面的 $(CRTOBJ)。
>
> ── 头文件依赖（**必须显式写**）────────────────────────────────────────────
> ⚠ cproc 没有 -MMD/-MD（不生成 .d），而 make 只比 .mo 与 .c 的时间戳。
> 少了 `$(HDRS)`，改 tm.h / threads.h / uart.h 之后 `make` 会报
> make: Nothing to be done for 'all'.
> hex **不重编** —— 而改的往往正是声明/宏，于是刷到板上的还是旧程序，
> 而且完全看不出哪里错（和 use_csr/Makefile 里 BUILD 那条坑同一类：
> **make 看不见的输入变了**）。
> ⚠ 依赖要挂在 **.asm 那条规则**上（重新跑 cproc/qbe 的那一步），不能只挂
> .mo：只挂 .mo 的话 make 会拿**旧的 .asm** 重汇编一遍，改动照样进不了代码，
> 而且打印一堆命令、看起来像重编过了 —— 比不修更危险。

