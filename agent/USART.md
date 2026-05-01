# USART 组件文档

##Overview
USART 组件是一套完整的同步/异步串口通信实现，包含 TX 发送器、RX 接收器、Controller 控制器三个模块。

## 模块列表

```
/home/user/srcs/myrisc-32/devices/usart/
├── usart-tx.v      # USART 发送器 (主模式)
├── usart-rx.v      # USART 接收器 (主/从模式)
├── usart-controller.v  # USART 控制器 (总线接口)
├── usart-full-tb.v     # 基础环回测试
└── usart-full-tb-v2.v  # 完整测试 (含配置)
```

## 核心模块详解

### 1. usart_tx - TX 发送器

**功能**：发送 8 位 UART/USART 帧（LSB first）

**接口**：
| 信号 | 方向 | 说明 |
|------|------|------|
| clk | input | 系统时钟 |
| rst | input | 异步复位 |
| req_we | input | 写请求 |
| req_valid | input | 请求有效 |
| req_wdata | input [7:0] | 要发送的数据 |
| req_ready | output | 发送器空闲 |
| req_done | output | 发送完成 |
| clk_out | output | 同步时钟输出（反相） |
| tx | output | 串行数据输出 |

**状态机**：
```
stat_ready → stat_start → stat_d0~stat_d7 → stat_fin → stat_done → stat_ready
```

**帧格式**：
```
tx: ──1──0──D0──D1──D2──D3──D4──D5──D6──D7──1──
    │  │                    │      │      │
    │  └─ 起始位           └──────┘      └─ 停止位
    └─ 空闲（高电平）
```

**特性**：
- ✅ 空闲高电平
- ✅ 起始位低电平
- ✅ LSB first 传输
- ✅ 自动产生同步时钟 `clk_out = ~clk`

---

### 2. usart_rx - RX 接收器

**功能**：接收 8 位 UART/USART 帧（LSB first）

**接口**：
| 信号 | 方向 | 说明 |
|------|------|------|
| internal_clk | input | 内部时钟（异步模式用） |
| rst | input | 异步复位 |
| external_clk | input | 外部时钟（同步模式用） |
| clk_sw | input | 时钟选择：1=external，0=internal |
| rx | input | 串行数据输入 |
| req_we | input | 写请求 |
| req_valid | input | 请求有效 |
| req_rdata | output [7:0] | 接收到的数据 |
| req_ready | output | 数据可读 |
| req_done | output | 接收完成 |

**时钟模式**：

**同步模式**（`clk_sw = 1`）：
- `external_clk` 来自主机的 `clk_out`
- RX 跟随时钟同步采样
- 无起始位检测（已由主机同步）

**异步模式**（`clk_sw = 0`）：
- 使用 `internal_clk`（本地晶振）
- 检测 `negedge rx` 启动接收
- 需预设相同波特率

**状态机**：
```
stat_ready → stat_d0~stat_d7 → stat_rx_fin → stat_ready
```

**特性**：
- ✅ 支持同步/异步模式（`clk_sw` 切换）
- ✅ 时钟边沿防竞争（下降沿更新，上升沿采样）
- ✅ 丢弃错过的帧（只在 `stat_ready` 检测起始位）

---

### 3. usart_ctrl - USART 控制器

**功能**：APB 从设备接口，连接 TX/RX 模块

**接口**：
| 信号 | 方向 | 说明 |
|------|------|------|
| clk | input | 系统时钟 |
| rst | input | 异步复位 |
| req_we | input | 写请求 |
| req_valid | input | 请求有效 |
| req_wdata | input [7:0] | 写数据 |
| req_rdata | output [7:0] | 读数据 |
| req_addr | input [7:0] | 地址 |
| req_ready | output | 准备好 |
| req_done | output | 完成 |
| tx | output | 串行输出 |
| rx | input | 串行输入 |
| clk_in | input | 外部时钟（从主机） |
| clk_out | output | 外部时钟输出（到从机） |

**寄存器映射**：

| 地址 | 功能 | 访问 |
|------|------|------|
| 0x00 | TX/RX 状态 | R/W |
| 0x01 | 时钟模式配置 | R/W |

**读写操作**：

**写 TX**（`req_we = 1, req_valid = 1, req_addr = 0`）：
1. 等待 `req_ready`
2. 写入 `req_wdata`（要发送的 8 位数据）
3. 等待 `req_done`

**读 RX**（`req_we = 0, req_valid = 1, req_addr = 0`）：
1. 等待 `req_ready`（`stat_rx_fin` 时）
2. 读取 `req_rdata`（接收到的数据）
3. `req_done` 置高一个周期

**配置时钟**（`req_we = 1, req_valid = 1, req_addr = 1`）：
```verilog
req_wdata[0] = 0;  // 异步模式（internal_clk）
req_wdata[0] = 1;  // 同步模式（external_clk）
```

**读取时钟配置**（`req_we = 0, req_valid = 1, req_addr = 1`）：
- 返回 `{7'b0, clk_sw}`

---

## 使用示例

### 同步模式（主机 + 从机）

```
┌─────────────────────┐         ┌─────────────────────┐
│      MASTER         │         │      SLAVE          │
│                     │         │                     │
│  usart_tx           │ ─ clk → │  usart_rx           │
│  └─ clk_out         │         │  └─ external_clk    │
│                     │         │                     │
│  TX 数据            │ ─ tx ──→│  RX 数据            │
└─────────────────────┘         └─────────────────────┘
```

### 异步模式（PC 串口通信）

```
PC ── UART ── rx ─→ usart_rx (internal_clk)
                 ↑
            9600 波特率预设
```

### 总线接口（通过 Controller）

```verilog
// 通过 APB 写 TX
wr_tx: begin
    req_addr = 8'h0;
    req_we = 1;
    req_wdata = 8'h78;  // 发送 0x78
    req_valid = 1;
    #120;
    req_valid = 0;
end

// 通过 APB 读 RX
rd_rx: begin
    req_addr = 8'h0;
    req_we = 0;
    req_valid = 1;
    #120;
    req_valid = 0;
end
```

---

## 测试

### 运行测试
```bash
cd /home/user/srcs/myrisc-32/agent
./run_test.sh
```

### 波形文件
- `/tmp/wave_usart_full.vcd` - 环回测试波形

---

## 关键设计特点

### 1. 同步/异步双模
- 通过 `clk_sw` 寄存器切换
- 同步模式更可靠（无时钟偏移）
- 异步模式兼容标准 UART

### 2. 主从模式支持
- TX 是主机（提供 `clk_out`）
- RX 可作为从机（使用 `external_clk`）
- 支持多级级联

### 3. 帧格式
- 8 位数据
- LSB first
- 1 起始位 + 1 停止位
- 无校验位

### 4. 总线接口
- 类 APB 协议
- 地址 0x00：TX/RX 数据
- 地址 0x01：配置寄存器

---

## 注意事项

1. **同步模式**：确保 `clk_out` 到 `external_clk` 的时钟路径延迟足够小
2. **异步模式**：发送端和接收端必须预设相同的波特率
3. **边沿检测**：异步模式下，`negedge rx` 是异步事件，建议加同步器（未来版本可能改进）
4. **帧丢失**：如果在接收过程中有新的起始位，当前帧会被丢弃

---

## 扩展建议

- ✅ 添加奇偶校验位
- ✅ 添加 7/9 位数据模式
- ✅ 添加波特率配置寄存器（异步模式）
- ✅ 添加 FIFO 缓冲（提高吞吐量）
- ✅ 添加流控（RTS/CTS）

---

**文档版本**：1.0  
**更新日期**：2026-04-30  
**模块路径**：`/home/user/srcs/myrisc-32/devices/usart/`
