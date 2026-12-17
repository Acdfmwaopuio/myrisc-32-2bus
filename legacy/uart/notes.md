# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `legacy/uart/proto-tb.v`

### 原第 2–30 行

> proto-tb.v -- legacy/uart 总线握手协议 + 收发功能验证
>
> 为什么需要这个 tb
> tx-tb.v / rx-tb.v 只把 req_valid 置位一拍就撤, 从不检查 req_done; 并且用
> 层次引用直接抓内部寄存器 (rx-tb.v 把 .req_rdata() 悬空后读 urx.data),
> 因此它们绕过了总线协议本身。
>
> 历史事实: uart_tx 曾经在寄存器读/写时永远不产生 req_done (寄存器应答态是
> 12, 而 req_done = (status==10)), 而真实主机 (cpu_2bus_ver.v 的微码把
> req_done 接进 mc_wait_signals) 会一直等它 —— CPU 永久挂死。那两个 tb
> 对此全部"通过"。
>
> 本 tb 的纪律
> 1. 每个事务都走完整协议:
> 等 req_ready -> 拉 req_valid -> 断言 req_done 在超时前出现 -> 撤 req_valid
> 2. 未实现地址也必须按时应答 (防挂死回归)
> 3. TX 只从端口 tx 做黑盒解码: 起始位 / 8 个数据位(LSB 先) / 停止位 / 位周期
> 4. RX 只从端口 rx 灌入真实帧, 再经总线读回, 不引用任何内部信号
>
> 编译运行 (本文件与同目录其他 *-tb.v 都叫 module tb, 必须单独编译)
> iverilog -o /tmp/proto.vvp legacy/uart/proto-tb.v \
> legacy/uart/uart-tx.v legacy/uart/uart-rx.v && vvp /tmp/proto.vvp
>
> 退出码: 全部通过为 0, 有失败为 1 (便于脚本判断)

### 原第 79–84 行

> 常驻 TX 黑盒解码器
> 只看端口 tx, 检测起始位下降沿 -> 半位对齐 -> 采 8 位(LSB 先) -> 停止位。
> 完成一帧就 tx_frames++, 并记下数据与停止位电平。
> (常驻而非 fork, 避免与总线事务竞争共享变量)

## `legacy/uart/rx-tb.v`

### 原第 1–16 行

> rx-tb.v -- uart_rx 测试平台 (仿照 tx-tb.v)
>
> uart_rx 现在要先 "主动进入监听状态"(写 addr1=1) 才会去等 rx 的下降沿,
> 抓到起始位后才开始按位采样。所以这里用两条独立总线:
> 先把 rx 置成监听 -> 空等一会儿(线上仍是空闲高) -> 再让 tx 开始发。
> (如果两条总线合一, 写 addr1 会同时把 tx 启动, rx 只是晚一拍抓到边沿)
>
> 寄存器:
> uart_tx: addr0=data        待发送字节
> addr1=1           启动发送
> addr2=reload      位周期 = reload + 1 个 clk
> uart_rx: addr1=1           进入监听状态(等 rx==0)
> addr2=reload      位周期 = reload + 1 个 clk
> req_rdata         收到的字节

## `legacy/uart/uart-tx.v`

### 原第 42–45 行

> 我把请求启动和写入数据放在一起，
> 是为了可以写入数据后使用寄存器的自增命令
> 然后sw一次马上发起发送请求
> 写入待发送数据

