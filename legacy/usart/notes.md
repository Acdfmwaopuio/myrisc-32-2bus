# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `legacy/usart/hello_usart.c`

### 原第 1–10 行

> hello_usart.c -- 最小串口程序：一直往用户串口打 "hello world"
>
> 寄存器细节都收在 devices/std-uart/uart.h 里。这里以前自己抄了一份，
> 而且 DATA 用的是**字节**指针 —— 同一份寄存器被写成了两种口径
> （uart_dev 是按 addr[4:2] 译码的 32 位寄存器，写字节只动低 8 位，
> 虽然能用，但和别的程序对不上，排查时先得怀疑这一点）。
>
> 仿真里用 DIV=0：位周期 1 拍，配合"一个时钟一位"的 virt_term 正好。
> 真机上要按实际时钟定：13.5MHz/115200 -> 116，27MHz/115200 -> 233（默认）。

## `legacy/usart/usart_ctrl_model.c`

### 原第 1–17 行

> uart_dev（片上串口）的 C 侧寄存器模型
>
> 对应 RTL：devices/std-uart/uart_dev.v
> 基址 0xFFFF_F400（doc/dma-design.md §3），即从 r0 出发偏移 -0x0C00。
>
> ⚠ 与旧的 usart_ctrl **不兼容**。旧的是 8 位宽：
> +0 = data，+1 = cfg(clk_sw / tx_done / rx_req)
> 新的是 32 位寄存器：
> +0x00 DATA   写 = 入 TX FIFO（要求 tx_ready）；读 = 从 RX FIFO 取一个
> +0x04 DIV    波特分频，位周期 = DIV + 1 个 clk（复位 116）
> +0x08 STAT   只读，见下
>
> 为什么要 DIV 寄存器而不是 parameter：综合后实际时钟会变（13.5MHz / 27MHz /
> nextpnr 报的 fmax），写死在 parameter 里换个时钟就得重出比特流。
> 13.5MHz / 115200 -> 116      27MHz / 115200 -> 233

