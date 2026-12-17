# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/dbg-con/dbg_con.h`

### 原第 1–40 行

> dbg_con.h -- 调试控制台（P3.5）的软件侧：程序往调试终端打字符
>
> #include "../devices/dbg-con/dbg_con.h"        // 路径按程序自己的位置写
>
> dbg_puts("hello\r\n");
> dbg_hex(0xDEAD, 4);                          // "dead"
> dbg_dec(12345);                              // "12345"
>
> 它是什么
> 程序 -> 主机的**调试输出通道**：字符走 CSR 15，由 DM 经调试 UART
> （pin 69/70，板载 USB 串口）发给主机，主机的 `con` / `c wait` 会把它们
> 打印出来。所以**不需要再给 uart1（pin 73/74）插一根线**。
>
> 它**不是**用户 UART 的替代品：没有输入方向（`uart_getc` 那套仍然用
> uart1）、不追求速度、没有 FIFO。就像 gdb 的日志输出 —— 只用来调试。
>
> 契约（RTL: rtl-design/cpu_2bus_ver.v、tops/dbg/dbg.v；主机: tops/dbg/dbg_host.py）
> CSR 15（csrr / csrrw 的号 = R[rs2] + sext12(offset)，这里 rs2 = r0）
> 读 bit0 = 1 ：上一个字符已被主机取走，可以写下一个
> 写 低 8 位  ：一个字符
> CSR 15 在 CPU 内部是"未实现的号"：读回只有 bit0，写不动任何架构状态。
>
> 速度 / 丢字符（这是设计选择，不是 bug）
> 没有 FIFO，每发一个字符要等主机把它取走（通常几 ms，取决于主机轮询）。
> 所以打印期间目标会被拖慢 —— 例如一行 40 个字符约 0.1s。
> · 没人在看（主机没 attach、或 attach 了但没在 `con` 里）：DM 让 ready 恒 1，
> 字符直接丢、**不拖慢程序**（丢弃计数可以在主机的 `con`/`stat` 里看到）；
> · 主机中途掉线：dbg_putc 有约几十 ms 的有界等待，超时就丢掉这个字符，
> **绝不会把目标挂死**。
>
> 代码大小
> cproc **不做死代码消除**：头文件里的 static 函数只要被 include 就会编出来，
> 哪怕没调用。只要 putc 就 `#define DBG_CON_NO_FMT` 再 include，能省几百字节。
> 实现本体（dbg_putc）在 dbg_con.s，由 boot/mkboot.sh / boot/mkexe.sh 自动链进来。

## `devices/dbg-con/dbg_con.s`

### 原第 1–27 行

> dbg_con.s —— 调试控制台（P3.5）的程序侧最小绑定：一个字符一个字符地送
>
> 契约（RTL 见 rtl-design/cpu_2bus_ver.v 的「调试控制台」与 tops/dbg/dbg.v，
> 主机侧见 tops/dbg/dbg_host.py 的 con_read）：
>
> CSR 15（csrr / csrrw 的号 = R[rs2] + sext12(offset)；这里 rs2 = r0）
> 读 bit0 = 1 ：上一个字符已被调试主机取走，可以写下一个
> 写 低 8 位  ：一个字符 —— CPU 不认这个号（"未实现 CSR"），DM 在旁边
> 从**指令侧 CSR 写**的三根侧带线上把它捞走，经调试 UART
> 发给主机
>
> 为什么是汇编：cproc 没有内联汇编，C 代码拿不到 csrr / csrrw。
> 本文件由 boot/mkboot.sh 与 boot/mkexe.sh 和 crt0 一起链进程序（几十字节）。
>
> 调用约定：a0 = 字符（同 C）；只用 t0 / t1（都是调用方保存）；不动 ra、不占栈。
>
> 为什么要有超时
> 没有 FIFO，所以"软件等主机取走"是唯一的流控。但目标可能上电自跑、没人连
> 调试器 —— 那时 DM 会让 CSR 15 的 bit0 恒 1（见 dbg.v 的 con_watching），
> 字符被丢；这里的超时是第二道保险：主机**中途掉线**时（DM 已经以为有人在
> 看，于是 bit0 一直 0），最多等几十 ms 就把这个字符丢掉继续跑，绝不挂死目标。
>
> ⚠ 超时轮数受 `li` 只能装 16 位有符号的限制（最大 32767）。
> 30000 轮 × 每轮约 4 条指令 ≈ 几十 ms @27MHz。

