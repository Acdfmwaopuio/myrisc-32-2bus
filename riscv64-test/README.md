# RISC-V MMIO 测试

## 用途

验证 cproc + QBE (rv64 后端) 对 volatile MMIO 访问的正确性。

## 测试文件

| 文件 | 说明 |
|------|------|
| `test_mmio.c` | 基础 MMIO 场景（双读、写后读、非 volatile 对照） |
| `test_poll.c` | MMIO 轮询模式（忙等待、中断服务例程） |

## 使用方法

```sh
# 生成 RISC-V 汇编
cd ../qbe-1.2
../cproc/cproc-qbe ../riscv64-test/test_poll.c | \
  ./qbe -t rv64 -o /tmp/test_poll_rv64.s

# 查看结果
cat /tmp/test_poll_rv64.s
```

## 验证要点

检查输出汇编中 volatile 读是否完整保留：

### poll_status（忙等待轮询）
```
.L1:
    lw t0, 0(t0)         ← 第一次 volatile 读 ✅
    ...
    lw t0, 0(t0)         ← 第二次 volatile 读 ✅
    beqz t0, .L1
```

**两个 load 都必须存在**，缺少任意一个说明 barrier 未生效。

### irq_handler（ISR 风格）
```
    lw t0, 0(t0)     ← 读 status_reg ✅
    ...
    sw t2, 0(t1)     ← 清 status_reg ✅
    ...
    lw t0, 0(t0)     ← 读 data_reg ✅
```

所有 volatile 读写必须保留且保持顺序。

## 安装 RISC-V 工具链（可选）

如需汇编/链接验证：

```sh
sudo apt install binutils-riscv64-unknown-elf
riscv64-unknown-elf-as -march=rv64im -o /tmp/test.o /tmp/test_rv64.s
```
