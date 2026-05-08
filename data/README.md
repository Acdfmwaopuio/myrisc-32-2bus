# microcode 数据文件格式说明

## 文件清单

| 文件 | 用途 |
|------|------|
| `mcode_init.hex` | 微码控制字存储体，`$readmemh` 加载 |
| `oem.hex` | opcode 入口地址映射表，`$readmemh` 加载 |
| `ram_init.hex` | CPU 内存初始化（测试程序） |

---

## mcode_init.hex

格式：Verilog `$readmemh` 标准格式，32-bit 十六进制字。

```
@<地址>           ← mcode 数组下标（十六进制，9-bit，范围 000-1FF）
<8位十六进制数>    ← 32-bit 微码控制字
<8位十六进制数>    ← 一条指令的多步按地址顺序排列
...
```

例（IF 取指的 4 步微码）：
```
// ifetch-public-operate (0x0), 4 words
@000
01001400       ← step 0: PC 就绪
0207D400       ← step 1: 发起总线读请求
8007D400       ← step 2: 等待总线完成，锁存指令
09001000       ← step 3: 加载译码后的 opcode，切换执行阶段
```

控制字位域定义见 `mctrl_signal_bitmap.vh`。

---

## oem.hex

格式：Verilog `$readmemh` 格式，12-bit 十六进制数。

```
@<opcode>         ← opcode 值（十六进制，范围 00-FF）
<3位十六进制数>    ← 该 opcode 在 mcode 中的起始地址
```

例：
```
// addi (0x1), 1 word
@01              ← opcode 0x01 (addi)
004              ← 入口地址 = 4（mcode[4] 处是 addi 的控制字）
```

未实现的 opcode 指向 `000`（IF 入口），保证误执行时自动回取指。

---

## 生成

两个文件均由 `tools/mcode_processor/mcode_packer.py` 自动生成：

```bash
cd /home/user/srcs/myrisc-32
python3 tools/mcode_processor/mcode_packer.py
```

源微码文件在 `tools/mcode_processor/output/` 下，每文件一条指令，文件名格式 `<opcode>-<指令名>.hex`。
