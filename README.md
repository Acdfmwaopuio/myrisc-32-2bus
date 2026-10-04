# MyRISC-32（2-bus）

> ## 本机及其衍生设计，永远不阻止所有者运行任何程序！
>
> **This machine, and any design derived from it, must never prevent its
> owner from running any program.**

这条声明是本项目的**第一原则**，优先于任何其他考虑 —— 包括"安全""认证""商业需求"。

（英文那份不是装饰：会拿它做衍生设计的人多半不读中文，而这句话的价值恰恰在于
让**别人**知道你的底线在哪。）

## 它具体是什么意思

四条可以逐条检查的行为，不是口号：

1. **引导器不校验载荷签名。** TF 卡上放什么程序就跑什么程序，没有白名单、没有
   公钥、没有"未授权固件"。

2. **引导器不写入自身的配置存储、微码或比特流。** 所以装载任何程序都不可能把
   设备变砖 —— 坏程序最坏也只是跑飞，重刷一下配置 flash 就回来了。

3. **RTL 里没有 secure-boot 钩子、没有密钥槽、没有熔丝门控。** 不是"没启用"，
   是**没有地方可以装**。

4. **调试口保持无限制**，配置 flash 永远可以用 `openFPGALoader` 重刷。恢复路径
   是这台机器永不失效的一部分。

任何基于本项目的设备都应当满足这四条。做不到的，就不是作者认可的 MyRISC-32 设备。

## 反过来说

这条声明的实现方式**不是**"法律禁止别人上锁"，而是**这台机器里根本没有锁**：
引导器只读、不验签、不留状态。没有需要绕过的检查，没有需要索要的密钥。

所以给这个 bootloader 加"从卡上自更新"之类的功能时要意识到：那会同时引入变砖的
可能、和第一个"需要保护的东西" —— 也就是第一原则开始被侵蚀的地方。

## 文档在哪

| 想了解 | 看 |
|---|---|
| 怎么干活、规矩是什么 | `AGENTS.md` |
| 内存图 / DMA 设计 | `doc/dma-design.md` |
| 指令集 | `doc/OPCODES.md`、`doc/instruction-checklist.md` |
| 汇编语法 / ABI | `doc/assembly_syntax.md`、`doc/abi.md` |
| 握手总线协议 | `agent/握手总线协议.md` |
| 调试系统 | `doc/debug-system-design.md` |
| bootloader 与载荷（main.exe） | `boot/README.md` |
| 微码数据格式 | `data/README.md` |

## 构建

见 `Makefile` 与各子目录的 `Makefile`。规范与限制（不要擅自综合、回归怎么跑）
写在 `AGENTS.md` 里。
