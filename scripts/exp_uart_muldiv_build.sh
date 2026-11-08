#!/usr/bin/env bash
# ============================================================================
#  带「片上串口 uart1 + 硬件乘除法」的整板比特流 —— 生成命令
#
#  产物：tops/dbg/build/pico_dbg.fs
#  分支：master（当前已含单沿化，fmax 基线见 exp_single_edge_pnr.sh）
#
#  ⚠ 本脚本由**人**自己跑（AGENTS.md §1）；agent 不代跑 yosys/nextpnr/pack。
#
#  一、改了哪两个开关
# ----------------------------------------------------------------------------
#    默认 tops/dbg 构建： extra_flags = -D DBG            （另有默认 -D RAM_INIT）
#    本脚本：             extra_flags = -D DBG -D USE_USART -D USE_MULDIV
#
#  1) -D USE_USART  打开片上第二个串口 uart1
#       * 它挂在北桥的**设备 6**，MMIO 基址 0xFFFF_F400，own[6] 可以交给 DMA。
#       * 引脚 dbg.cst 里已经有了：uart1_rx = pin 74，uart1_tx = pin 73。
#       * uart_dev.v 常驻 rtl_srcs（Makefile:40 的说明），**不需要改源文件清单**。
#       * 寄存器（devices/std-uart/uart_dev.v，32 位布局）：
#           +0x00 DATA  写=入 TX FIFO（要求 tx_ready）  读=从 RX FIFO 取一个
#           +0x04 DIV   位周期 = DIV+1 个 clk。**必须写字**
#                       13.5MHz -> 116，27MHz -> 233
#           +0x08 STAT  bit0 tx_ready(TX FIFO 未满) / bit1 rx_req / bit2 tx_busy
#                       bit3 rx_full / bit4 rx_empty
#
#       ⚠ 别和调试串口搞混：dbg_rx/dbg_tx（pin 70/69，115200，dbg_reload=233）
#         是 -D DBG 的 DM 自带的，**一直都在**，跟 USE_USART 无关。
#         "能打印的串口"你其实已经有了；USE_USART 多给的是给应用程序用的口。
#
#  2) -D USE_MULDIV  打开 alu.v:63 里的硬件乘除单元（divider_32 / multiplier_32）
#       * 默认是裁掉的，所以**默认板上程序里一条乘除都不能有**
#         （见 tops/dbg/prog/led_flow_c.c 的警告）。
#       * 打开后：mulu/divu/remu/remiu 走硬件快路径（仿真实测 11 拍），
#         muliu/diviu 满程 45 拍（run.sh 的 IPC 表）。
#       * mul32.v / div32.v 本来就在 rtl_srcs 里，同样不用改清单。
#
#       ⚠ 顺带查出来的**既有**缺陷（不是本次改动引入）：mul32 的移位加里
#         `{prod_hi + multiplicand, prod_lo}` 是 **32 位加法**，高半部分的进位
#         被丢掉，所以 **product_high（= OP_MULH）对大数是错的**（低位永远是对的）。
#         已用黄金模型逐位复现，旧版/新版一模一样。目前**打不到**：汇编器
#         （tools/assembler/src/instruct_def.c）只有 muliu/mulu，**没有 mulh
#         助记符**，所以 OP_MULH 没有入口；但将来谁把 64 位乘法接上就会踩到。
#         修法很小（product 加宽 1 位让进位有地方放），但要单独提交。
#
#  二、⚠ 时序预警（这次的重点，跑完必须先看这个）
# ----------------------------------------------------------------------------
#    背景（已实测）：mul32.v / div32.v 原来是**两相流水** ——
#      posedge 算加法/减法存进流水寄存器，negedge 再收进 product/rem_quot_temp。
#    上一轮把 CPU 核和 intr_ctrl 单沿化，整板 fmax 才从 28.60 提到 40.55 MHz；
#    一开 USE_MULDIV，这两个 negedge 触发器就活了，cross-edge 路径重新出现：
#      cpu_clk fmax 40.55 -> 27.28 MHz，关键路径回到 posedge -> negedge，
#      终点 soc.cu.au.mtpl_unit.product_high_DFFNRE_Q_26.CE，
#      18.33 ns = 7.18 logic + 11.15 routing（半周期预算）。
#    板上 27MHz 只剩 1% 余量 —— 这次综合要看的正是**它有没有被修掉**。
#
#    修法（已落地，见 rtl-design/mul32.v / div32.v 的文件头）：把两相合成
#    **一个 posedge 块**，流水寄存器退化成纯组合中间量（省掉 64+128 个 DFF），
#    模块里不再有 negedge。期望：关键路径的边沿关系回到 posedge -> posedge，
#    fmax 回到 40 MHz 量级（具体以 PnR 为准，还要和 UART/乘除新增的逻辑一起看）。
#
#    如果 fmax 仍然低于 27 MHz：这块板子的 27MHz 晶振是**直连**的（没有 PLL），
#    时序分析不收敛就等于上板不稳 —— 把 log 贴回来接着查，别蒙混上板。
#
#  三、⚠ make 不会因为 user_flags 变了而重编
# ----------------------------------------------------------------------------
#    synth_file 的依赖里只有源文件和程序，**没有 extra_flags**。
#    所以不删旧产物的话，`make bit` 会直接说 "up to date"，
#    你还以为重编了、其实拿到的是上一版比特流。脚本里已经带上 rm。
#
#  四、上板之后：程序不用重新综合
# ----------------------------------------------------------------------------
#    比特流和程序是分开的：烧上这个比特流后，用 DM 下载程序即可，不用重综合。
#       python3 tops/dbg/dbg_host.py --prog <prog> --secs 20 --restore
#    现成的串口测试程序：devices/usart/hello_usart.c
#      ⚠ 它里面是 `#define UART_DIV_SIM 0`（仿真用），真机 27MHz 要改成 **233**。
# ============================================================================
set -eu

REPO=/home/user/srcs/myrisc-32-2bus
BDIR=$REPO/tops/dbg
TAG=pico_dbg
LOG=/tmp/pnr_uart_muldiv.log
FLAGS="-D USE_USART -D USE_MULDIV"

cd "$BDIR"

# ---- 0) 确认在哪条分支/哪个提交上（这次是 master，不是实验分支）----
git -C "$REPO" log --oneline -1
git -C "$REPO" status --short

# ---- 1) 删旧产物：flags 变了 make 不会自己重编（见文件头「三」）----
rm -f "build/${TAG}_syn.json" "build/${TAG}_pnr.json" "build/${TAG}.fs"

# ---- 2) 综合 + 布局布线 + 打包（整板，约 10~15 分钟）----
#   ⚠ 千万别覆盖 extra_flags：tops/dbg/Makefile:62 的 -D DBG 会一起没掉，
#     DM 被整块裁掉，现象是"串口完全没反应"。只传 user_flags。
make bit build_save=1 user_flags="$FLAGS" 2>&1 | tee "$LOG"

# ---- 3) 关键指标 ----
echo "=== fmax（必须 >= 27 MHz，见文件头「二」）==="
grep -n "Max frequency for clock" "$LOG" || true
echo "=== 关键路径的边沿关系（退回 cross-edge 就说明乘除单元的 negedge 在拖后腿）==="
grep -n "Critical path report for clock" "$LOG" || true
echo "=== 资源（BSRAM 基线已占 26/46，LUT4 57%，看会不会爆）==="
grep -A24 "Device utilisation" "$LOG" | head -26 || true
echo "=== 比特流 ==="
ls -l "build/${TAG}.fs"

# ---- 4) 上板 ----
#   先只下到 SRAM 试（掉电即失，最安全）：
#     cd $BDIR && make just_run build_save=1 user_flags="$FLAGS"
#   确认没问题再烧 flash（掉电保留）：
#     cd $BDIR && make flash    build_save=1 user_flags="$FLAGS"
#
# ---- 5) 对照 ----
#   不带这两个开关的基线（单沿化后）：cpu_clk fmax = 40.55 MHz，
#   关键路径 posedge -> posedge，24.66 ns。完整记录：
#     exp_single_edge_pnr.sh 的「实验结果」段 / /tmp/pnr_single_edge_v3.log
