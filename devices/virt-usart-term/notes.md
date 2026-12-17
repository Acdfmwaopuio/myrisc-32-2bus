# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/virt-usart-term/test-prtf-simple.c`

### 原第 3–9 行

> 新内存图：片上串口 uart_dev 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00。
>
> ⚠ 寄存器布局是 32 位的（devices/std-uart/uart_dev.v）：
> +0x00 DATA 写=发一个字节（要求 tx_ready） 读=从 RX FIFO 取一个
> +0x04 DIV  位周期 = DIV+1 个 clk（复位 116 = 13.5MHz 下 115200）
> +0x08 STAT bit0 tx_ready / bit1 rx_req / bit2 tx_busy / bit3 rx_full / bit4 rx_empty
> DIV 一定要写**字**（32 位），别用 char —— 只写低字节会让高字节成为不确定值。

## `devices/virt-usart-term/test-rx-tx-simple.c`

### 原第 1–7 行

> 新内存图：片上串口 uart_dev 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00。
>
> ⚠ 寄存器布局是 32 位的（devices/std-uart/uart_dev.v）：
> +0x00 DATA 写=发一个字节（要求 tx_ready） 读=从 RX FIFO 取一个
> +0x04 DIV  位周期 = DIV+1 个 clk（复位 116 = 13.5MHz 下 115200）
> +0x08 STAT bit0 tx_ready / bit1 rx_req / bit2 tx_busy / bit3 rx_full / bit4 rx_empty
> DIV 一定要写**字**（32 位），别用 char —— 只写低字节会让高字节成为不确定值。

## `devices/virt-usart-term/test-tx-simple.c`

### 原第 1–7 行

> 新内存图：片上串口 uart_dev 在 0xFFFF_F400，从 r0 出发偏移 -0x0C00。
>
> ⚠ 寄存器布局是 32 位的（devices/std-uart/uart_dev.v）：
> +0x00 DATA 写=发一个字节（要求 tx_ready） 读=从 RX FIFO 取一个
> +0x04 DIV  位周期 = DIV+1 个 clk（复位 116 = 13.5MHz 下 115200）
> +0x08 STAT bit0 tx_ready / bit1 rx_req / bit2 tx_busy / bit3 rx_full / bit4 rx_empty
> DIV 一定要写**字**（32 位），别用 char —— 只写低字节会让高字节成为不确定值。

