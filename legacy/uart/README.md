# legacy/uart —— 已归档的"自己写的串口"，**不要再用**

2026-10-02 从 `devices/uart/` 原样移到这里。原因：这套收发实现有结构性的毛病，
已经被 `devices/std-uart/`（`uart_rx_std_impl.v` / `uart_tx_std_impl.v` /
`uart_dev.v`，同时给硬件调试模块 DM 复用）整套取代。

## 它到底坏在哪

| 文件 | 毛病 | 后果 |
|---|---|---|
| `uart-rx.v` | **单次触发 + 电平检测**：每收一个字节都要重新写 `addr1=1` 武装一次，而武装动作本身有延迟 | 该偏移**逐字节累积**，背靠背的多字节帧在结构上就收不了；主机必须"发一个等一个" |
| `uart-tx.v` | 输出是组合的 `assign tx = data_buf[status]`，`status` 是 4 位计数器 | 空闲线上 `10(1010) -> 0(0000)` 回卷时多位同时翻转，中间态会瞬时选中 `data_buf[8]` 或 `data_buf[2]`（都等于上一字节的 `data[0]`）→ 线上冒出一个**窄低脉冲**，PC 侧当成起始位，整字节早采一位（`0x14` 收成 `0x28`） |

两个替换品的共同做法：**采样点与输出都关进触发器**，并且不再和"总线从机"那一层
耦合（见 `devices/std-uart/uart_rx_std_impl.v` / `uart_tx_std_impl.v` 顶部的说明）。

## 谁还引用这里

| 位置 | 性质 |
|---|---|
| `tops/uart-test/` | 这套 uart 的**上板验证外壳**（顶层 + 约束 + `host_test.py`）。它测的就是这份实现，所以路径已跟着改成 `legacy/uart/`；不打算再用了就把它一起归档 |
| `tops/uart-mem/uart_mem_core.v`、`tops/uart-mem/Makefile` | 只是**注释里提到**这段历史，实际并**不依赖**本目录 |
| `doc/debug-system-mcu-bridge.md` | 引用了 `uart-rx.v` 的 16× 过采样当**技术先例**（那个思路本身没错，错的是单次触发那部分） |

## 同名不同物的坑

`uart1_test.s`（用户串口的上板功能测试）**曾经**也放在 `devices/uart/`，但它测的
一直是 `devices/std-uart/uart_dev.v`。它已搬到 `devices/std-uart/uart1_test.s`，
别拿它当这套实现的测试。
