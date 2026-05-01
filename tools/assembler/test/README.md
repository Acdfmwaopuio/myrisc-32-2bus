# MyRISC-32 测试示例

## 测试文件

- `test_demo.asm` - 综合测试程序
- `test_demo.hex` - Verilog hex 输出（用于 $readmemh）
- `test_demo.bin` - 二进制输出

## 运行测试

```bash
cd /home/user/srcs/myrisc-32/tools/assembler

# 生成 hex 文件
./bin/parser_test -i test/test_demo.asm -o test/test_demo.hex -f hex

# 生成二进制文件
./bin/parser_test -i test/test_demo.asm -o test/test_demo.bin -f bin

# 查看 hex 文件
cat test/test_demo.hex

# 查看二进制（十六进制）
xxd test/test_demo.bin
```

## 测试程序说明

```asm
.org 0

main:
    addi    r1, r0, 10      // r1 = 10
    addi    r2, r0, 20      // r2 = 20
    add     r3, r1, r2      // r3 = r1 + r2 = 30
    
    lw      r4, r0, 256     // r4 = mem[256]
    sw      r0, r4, 260     // mem[260] = r4
    
    beq     r1, r2, @skip   // if (r1 == r2) jump to skip
    addi    r5, r0, 1       // r5 = 1 (not executed)
    
skip:
    beq     r1, r1, @done   // always jump (r1 == r1)
    addi    r5, r0, 2       // skipped
    
done:
    nop
    iret

.org 256
    addi    r0, r0, 0x1234  // 数据
```

## Hex 文件格式

```
// 注释行
@地址
字节 0 (LSB)
字节 1
字节 2
字节 3 (MSB)
```

示例：
```
@00000000
//00000000 addi r1, r0, 0x000A
01          // opcode: ADDI
01          // rd=r1, rs1=r0
0A          // imm low byte
00          // imm high byte
```

## Verilog 使用示例

```verilog
reg [31:0] instruction_memory [0:1023];

initial begin
    $readmemh("test_demo.hex", instruction_memory);
end

// 取指令
wire [31:0] current_instr = instruction_memory[pc >> 2];
```

## 指令编码

| 指令 | Opcode | 格式 | 编码 |
|------|--------|------|------|
| nop | 0x00 | NONE | `00 00 00 00` |
| addi | 0x01 | I-type | `01 rd,rs1 imm16` |
| add | 0x11 | R-type | `11 rd,rs1 rs2` |
| lw | 0x31 | I-type | `31 rd,rs1 imm16` |
| sw | 0x41 | SW-type | `41 rs1,rs2 imm16` |
| beq | 0x21 | SW-type | `21 rs1,rs2 offset16` |
| iret | 0x50 | NONE | `50 00 00 00` |

## 二进制布局

```
字节 0: opcode (8 bits)
字节 1: rd[3:0], rs1[3:0] (4+4 bits)
字节 2-3: 立即数/偏移量/rs2 (16 bits)
```

示例（addi r1, r0, 10）：
```
0x01 0x01 0x0A 0x00
 │   │    │    └─ 立即数高 8 位 (0)
 │   │    └───── 立即数低 8 位 (10)
 │   └────────── rd=1, rs1=0
 └────────────── opcode=ADDI
```
