# autotest — I/R 型指令微码回归测试

针对「把 pc+4 并入取指公操作、各指令体去掉自己的 `end_instruct`」这次微码改动，
验证 19 条 I 型 / R 型指令仍然正确执行。

> 注：本目录只做测试。`data/*.hex` 与 `mcode_srcs/` 是被测对象，不属于测试。

## 一键运行

```bash
bash test-instr/autotest/run.sh          # 19 条 I/R 回归
bash test-instr/autotest/run_muldiv.sh   # 6 条乘除，单独跑
```

退出码：`0` = 全过；`1` = 有失败 / 超时 / 汇编编译错误。
所有中间产物都在本目录 `build/`（已被根 `.gitignore` 忽略）。

## 输出格式（给 LLM agent 解析）

```
    marker A (r15=0x000000aa) 出现在第 285 拍
  PASS  shli   r3 got=0x00000028
  FAIL  muliu  r6 got=0x00000000 exp=0x0000001e
AUTOTEST SUMMARY: 19/19 PASS, 0 FAIL
AUTOTEST RESULT: PASS          # 或 FAIL (...)
```

判据就一行：`grep '^AUTOTEST RESULT: PASS' build/autotest.log`。

## 测试内容（19 条 I/R）

**不使用 `sw` / `lw` / 分支** —— 这些指令的微码这次没改，和新的取指公操作交互
会干扰结果（实测 `sw` 之后的乘除法会读到 0）。所以：

- 只用 `addi`（属已改过的指令）+ 19 条被测指令；
- 结果全部留在寄存器里，tb 直接读 `soc.cu.rf.regs[]`；
- 寄存器只有 r1..r15、放不下 19 个结果，故分两批，用 r15 当 marker：
  - Phase A：12 条 → r3..r14，然后 `r15 = 0xAA`
  - Phase B：7 条 → r3..r9，然后 `r15 = 0xBB`
  - tb 见到 `0xAA` 抓第一批、见到 `0xBB` 抓第二批。

输入固定为 `r1 = 10, r2 = 3`：

| # | 指令 | 表达式 | 期望 |
|---|------|--------|------|
| 0 | shli  | 10 << 2 | 40 |
| 1 | roli  | rotl(10,2) | 40 |
| 2 | subi  | 10 - 4 | 6 |
| 3 | muliu | 10 * 3 | 30 |
| 4 | diviu | 10 / 3 | 3 |
| 5 | remiu | 10 % 3 | 1 |
| 6 | add   | 10 + 3 | 13 |
| 7 | cmp   | 10 > 3 (有符号) | 1 |
| 8 | and   | 10 & 3 | 2 |
| 9 | or    | 10 \| 3 | 11 |
| 10 | shl  | 10 << 3 | 80 |
| 11 | rol  | rotl(10,3) | 80 |
| 12 | sub  | 10 - 3 | 7 |
| 13 | xor  | 10 ^ 3 | 9 |
| 14 | cmpu | 3 < 10 (无符号) | 0xFFFFFFFF |
| 15 | mulu | 10 * 3 | 30 |
| 16 | divu | 10 / 3 | 3 |
| 17 | remu | 10 % 3 | 1 |
| 18 | not  | ~10 | 0xFFFFFFF5 |

## 乘除法单独测试（每条一次）

```bash
bash test-instr/autotest/run_muldiv.sh
```

- `muldiv.asm`：`r1=20, r2=6`，6 条指令各写一个互不覆盖的寄存器（r3..r8），
  同样不写内存、不用分支。
- `muldiv_tb.v`：释放复位后固定跑 3000 拍（`+cycles=` 可覆盖），
  读 `soc.cu.rf.regs[3..8]` 比对。

| # | 指令 | 目标 | 表达式 | 期望 |
|---|------|------|--------|------|
| 0 | muliu | r3 | 20 * 6 | 120 (0x78) |
| 1 | diviu | r4 | 20 / 6 | 3 |
| 2 | remiu | r5 | 20 % 6 | 2 |
| 3 | mulu  | r6 | 20 * 6 | 120 (0x78) |
| 4 | divu  | r7 | 20 / 6 | 3 |
| 5 | remu  | r8 | 20 % 6 | 2 |

判据：`grep '^MULDIV RESULT: PASS' build/muldiv.log`；波形 `build/muldiv.vcd`。

## 当前结果

**19/19 PASS**（`run.sh`）、**6/6 PASS**（`run_muldiv.sh`）。

### 修过的问题：多拍指令必须「等待字 + 占位字」

乘除这类带 `mc_wait_alu_done` 的多拍指令，`i_exec`/`r_exec` 去掉 `mctl_nrst` 后
**必须写成两个字**：

```
mctl_nrst & `i_exec` & `alu_op_mulul` & `mc_wait_alu_done`;   # 等待字：nrst=1，卡住等 done
`alu_op_add`;                                                  # 占位字：nrst=0，让 mpc 归零
```

原因：`mcode_ctrl_v2.v` 的 mpc 更新是 `if(rst || !nrst) mpc <= 0; ...`，
`!nrst` 优先级最高。

- 只写 1 个字且不带 `mctl_nrst`：刚启动就复位 mpc，把运算中的 0 写进寄存器。
- 只写 1 个字且带 `mctl_nrst`：`nrst=1` 时控制器不会归零，`done` 后只会 `mpc+1`
  （例如 muliu 在 0xB → 0xC），窜进相邻指令的微码。
- 「等待字 + 占位字」：等待字在 `done` 那拍已经用 `rf_we` 写回正确结果，
  占位字只需是一个非零、`nrst=0` 的字，把 mpc 拉回 0 即可（`alu_op_add` 就够，
  它不设 `rf_we`，不会写坏寄存器）。

受影响的 6 个文件：`06-muliu` `07-diviu` `08-remiu` `1B-mulu` `1C-divu` `1D-remu`。

> 提示：将来给 `lw`/`lb`/`sw`/`sb`/分支/jal 等（各自 `end_instruct` 收尾的指令）
> 做同样的改造时，也要注意它们是否还有多拍等待、终止字是否会把 pc 多加一次。

## 波形

```bash
gtkwave test-instr/autotest/build/autotest.vcd    # 或 build/muldiv.vcd
```

只导关键信号，**故意不含 64KB SRAM 和微码 BRAM**（否则 VCD 会非常大）：

| 分组 | 信号 |
|------|------|
| 取指/控制 | `pc_pointing` `mc_mpc` `mc_opcode` `mc_ctrl_signal` |
| IR/译码 | `ir_instruct_out` `id_opcode` |
| ALU | `alu_operate` `alu_done` `alu_res_comb` `au.result` |
| 寄存器堆写口 | `rf.we` `rf.wa` `rf.wd` |
| 总线 | `req_valid` `req_we` `req_addr` `req_wdata` `req_byte_en` `req_ready` `req_done` |

排查多拍指令时最有用的是 `mc_mpc` + `alu_done` + `rf.we/wa/wd`。

## 加/改用例

- 19 条那套：`test_ir.asm` 里改结果寄存器与 marker，`tb.v` 里 `expected[]`/`names[]`
  按序号一一对应改；注意 Phase A 是 r3..r14（12 个）、Phase B 是 r3..r9。
  新增条数超过寄存器容量时要相应调整分批/`localparam N`/`NPHA`。
- 乘除那套：改 `muldiv.asm` 的目标寄存器与 `muldiv_tb.v` 的 `expected[]`。

## 实现要点

- 预装镜像：tb 在 `#1` 先把 SoC 的 `virt_sram` 整块清零，再
  `$readmemh(<build>/xxx.hex, soc.mem.sram.data, 0, 65535)`。
  即使 `/tmp/main.hex` 有旧镜像也不会混进来；**本测试不写 `/tmp/main.hex`**。
- `vvp` 必须从仓库根执行：`mcode_ctrl_v2.v` 用相对路径 `./data/mcode_init.hex`
  和 `./data/oem.hex` 载入微码。`run*.sh` 已 `cd "$ROOT"`。
- 编译开关 `-D test -D USE_MULDIV`：前者让 `virt_sram` 清零、`regf` 可复位；
  后者打开 ALU 里的乘除法单元（否则乘除恒 0，会误判）。
- 源文件清单与根 `Makefile` 的 `rtl_srcs` 一致，见 `run.sh`。
