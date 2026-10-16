#!/usr/bin/env bash
#=============================================================================
# run_sdram_exec.sh -- "程序住 block0" vs "程序住 SDRAM" 吞吐量对拍
#
#   bash test-instr/autotest/run_sdram_exec.sh
#
# 做四件事：
#   1. 汇编 sdram_exec.asm（+ 跳板 sdram_exec_stub.asm）
#   2. **证明这份程序位置无关**：--text-base 0 与 --text-base 0x00800000 链接
#      出来的指令字节必须一模一样（hex 里的 `@地址` 指令行不算）——
#      不证这一条，"同一份二进制放两个地方"就只是口头假设。
#   3. 用 iverilog 编译 sdram_exec_tb.v + rtl-design/*.v + sdr_model.v
#   4. 同一个 vvp 跑两次：+case=bram / +case=sdram，抽出 METRIC 行做表
#
# 退出码：0 = 两个 case 都 PASS；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#
# 开关：
#   EXTRA_DEFS="-D ..."        透传额外 -D（sim_defs.sh 已默认加 -D BUS_PIPE，与板一致）
#   BUS_PIPE_DEF=              去掉 -D BUS_PIPE，跑"不带总线片"的对照
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/4] 汇编 =="
"$AS" -c -i "$DIR/sdram_exec.asm"      -o "$BUILD/sdram_exec.mo"      >/dev/null || exit 1
"$AS" -c -i "$DIR/sdram_exec_stub.asm" -o "$BUILD/sdram_exec_stub.mo" >/dev/null || exit 1
"$LD" -o "$BUILD/sdram_exec.hex"      -f hex -e _start --text-base 0 "$BUILD/sdram_exec.mo"      >/dev/null || exit 1
"$LD" -o "$BUILD/sdram_exec_stub.hex" -f hex -e _start --text-base 0 "$BUILD/sdram_exec_stub.mo" >/dev/null || exit 1

echo "== [2/4] 位置无关性：--text-base 0 与 0x00800000 的字节必须相同 =="
# 0x00800000 的入口不在 0，ld 会拦（复位向量硬连线到 0）—— 加 --payload 放行
if ! "$LD" -o "$BUILD/_base8m.hex" -f hex -e _start --text-base 0x00800000 --payload \
        "$BUILD/sdram_exec.mo" >/dev/null 2>&1; then
    echo "!! 0x00800000 链接失败"; exit 1
fi
# hex 的第一行段是 `@地址` 伪指令（$readmemh 的起始地址），字节内容才是要比的
grep -v '^@' "$BUILD/sdram_exec.hex"  > "$BUILD/_a.hex"
grep -v '^@' "$BUILD/_base8m.hex"     > "$BUILD/_b.hex"
if cmp -s "$BUILD/_a.hex" "$BUILD/_b.hex"; then
    echo "  ok   两份镜像指令字节完全一致（$(grep -vc '^@' "$BUILD/sdram_exec.hex") 行）"
else
    echo "  FAIL 两份镜像不一样 —— 说明程序里有绝对地址，测量前提不成立："
    diff "$BUILD/_a.hex" "$BUILD/_b.hex" | head -20
    exit 1
fi

echo "== [3/4] 编译仿真 =="
RTL_DIR="$ROOT/rtl-design"
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s sdram_exec_tb -o "$BUILD/sdram_exec.vvp" "$DIR/sdram_exec_tb.v" \
        "$ROOT/devices/sdram/sdr_model.v" "${RTL_SRCS[@]}"; then
    echo "EXEC RESULT: FAIL (compile error)"
    exit 1
fi

# 宽 RAM 是字数组，$readmemh 要字级 hex
python3 "$ROOT/tools/hex2words.py" "$BUILD/sdram_exec.hex"      "$BUILD/sdram_exec_words.hex"
python3 "$ROOT/tools/hex2words.py" "$BUILD/sdram_exec_stub.hex" "$BUILD/sdram_exec_stub_words.hex"

echo "== [4/4] 跑两种情况（27.0MHz，SDRAM 上电 200us 也在里面）=="
RC=0
: > "$BUILD/sdram_exec_metrics.txt"
for CASE in bram sdram; do
    LOG="$BUILD/sdram_exec_$CASE.log"
    TMPDIR="$BUILD" vvp "$BUILD/sdram_exec.vvp" \
        "+hex=$BUILD/sdram_exec_words.hex" \
        "+stub=$BUILD/sdram_exec_stub_words.hex" \
        "+case=$CASE" "+vcd=$BUILD/sdram_exec_$CASE.vcd" > "$LOG" 2>&1
    cat "$LOG"
    echo
    grep '^METRIC ' "$LOG" >> "$BUILD/sdram_exec_metrics.txt"
    grep -q '^EXEC RESULT: PASS' "$LOG" || RC=1
done

echo "================ 对比表 ================"
printf '%-22s %14s %14s %10s\n' "指标" "block0 (BSRAM)" "SDRAM" "SDRAM/BRAM"
# METRIC 行格式：METRIC <case> <name> <value>
val() { awk -v c="$1" -v k="$2" '$1=="METRIC" && $2==c && $3==k {print $4}' \
            "$BUILD/sdram_exec_metrics.txt"; }
row() {  # $1=name $2=标题
    local a b
    a=$(val bram  "$1"); b=$(val sdram "$1")
    printf "%-22s %14s %14s %10s\n" "$2" "$a" "$b" \
        "$(awk -v x="$a" -v y="$b" 'BEGIN{ if (x+0>0) printf "%.2fx", y/x; else print "-" }')"
}
row cyc_per_instr    "拍/指令（ALU循环）"
row mips             "MIPS"
row wr_cyc_per_word  "写 拍/字"
row wr_cyc_per_instr "写 拍/指令"
row wr_mbps          "写 MB/s"
row rd_cyc_per_word  "读 拍/字"
row rd_cyc_per_instr "读 拍/指令"
row rd_mbps          "读 MB/s"
row cyc_total        "整程序总拍数"
row sdram_read_cmds  "SDRAM READ 命令数"
row sdram_write_cmds "SDRAM WRITE 命令数"

echo
if [ $RC -eq 0 ]; then echo "==> EXIT 0 (两个 case 都 PASS)"; else echo "==> EXIT 1 (见上面 FAIL)"; fi
exit $RC
