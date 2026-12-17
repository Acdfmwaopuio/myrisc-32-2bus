#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

IV="iverilog -g 2012 -s sdram_dev_tb"
FIXED="sdram_32b.v sdr_model.v hsb_sdram_cfg.v sdram_dev.v sdram_dev-tb.v"
# 注入出来的变体写到 /tmp，**不落进源码树**（仓库 .gitignore 只管 build/ 与 *.vcd）
NEG="${TMPDIR:-/tmp}/sdram-neg"
mkdir -p "$NEG"

MODE="${1:-pos}"
case "$MODE" in pos|neg|all) ;; *) echo "用法: $0 [pos|neg|all]"; exit 2 ;; esac

RC=0

run_variant() {   # $1 = hsb_sdram.v 路径, $2 = hsb_sdram_win.v 路径, $3 = 变体名
    local word="$1" win="$2" name="$3"
    # shellcheck disable=SC2086
    $IV -o "/tmp/tb_sdram_$name.vvp" $FIXED "$word" "$win" 2>/dev/null || {
        echo "编译失败: $name"; return 1; }
    timeout 600 vvp "/tmp/tb_sdram_$name.vvp"
}

check() {   # $1 = 期望 (PASS/FAIL), $2 = 变体名, $3 = 输出文件
    if grep -aq "RESULT: $1" "$3"; then
        echo "  [OK]   $2 期望 $1，实得 $1"
    else
        echo "  [BAD]  $2 期望 $1，实得：$(grep -ao 'RESULT: [A-Z]*' "$3" | tail -1)"
        RC=1
    fi
}

inject() {   # $1 = 源文件, $2 = 输出文件, $3 = 原串, $4 = 替换串, $5 = 说明
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import sys
src, out, old, new = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
s = open(src).read()
assert s.count(old) == 1, f"注入点不唯一或不存在: {old!r} (count={s.count(old)})"
open(out, 'w').write(s.replace(old, new))
PY
    if [ $? -ne 0 ]; then echo "  [BAD]  $5：注入失败"; RC=1; return 1; fi
}

# 跑一个负例：$1=名字 $2=说明 $3=源文件 $4=注入点 $5=替换
neg_case() {
    local name="$1" desc="$2" src="$3" old="$4" new="$5"
    inject "$src" "$NEG/$name.v" "$old" "$new" "$name" || return
    echo "[$name] $desc"
    if [ "$src" = "hsb_sdram_win.v" ]; then
        run_variant hsb_sdram.v "$NEG/$name.v" "$name" > "/tmp/out_$name.log" 2>&1
    else
        run_variant "$NEG/$name.v" hsb_sdram_win.v "$name" > "/tmp/out_$name.log" 2>&1
    fi
    grep -aE "FAIL|RESULT" "/tmp/out_$name.log" | sed -n '1,3p'
    check FAIL "$name" "/tmp/out_$name.log"
}

if [ "$MODE" = "pos" ] || [ "$MODE" = "all" ]; then
    echo "=== [正例] sdram_dev（窗口层 + 字级层 + hsb_sdram_cfg + sdram_32b + 颗粒模型）==="
    run_variant hsb_sdram.v hsb_sdram_win.v pos > /tmp/out_pos.log 2>&1
    sed -n '/\[10\]/,$p' /tmp/out_pos.log | sed -n '1,20p'
    echo
    if grep -aq "RESULT: PASS" /tmp/out_pos.log; then
        echo "  [OK]   正例 PASS"
    else
        echo "  [BAD]  正例没有 PASS"; RC=1
    fi
fi

if [ "$MODE" = "neg" ] || [ "$MODE" = "all" ]; then
    echo
    echo "=== 负例（期望全部 FAIL）==="

    neg_case nc1 "字级层 req_ready 不带 accepting 门控" hsb_sdram.v \
        'assign req_ready = (status_r == st_ready) && sd_accepting;' \
        'assign req_ready = (status_r == st_ready);'

    neg_case nc2 "字节使能取反（DQM = req_byte_en）" hsb_sdram.v \
        'assign sd_din_be = req_byte_en;' \
        'assign sd_din_be = ~req_byte_en;'

    neg_case nc3 "字级层地址右移一位（漏接 addr[0]）" hsb_sdram.v \
        'assign sd_addr   = req_addr[ADDR_W-1:0];' \
        'assign sd_addr   = req_addr[ADDR_W:1];'

    neg_case nc4 "字级层 req_done 恒 1（与事务脱钩）" hsb_sdram.v \
        'assign req_done  = (status_r == st_done);' \
        "assign req_done  = 1'b1;"

    neg_case nc5 "窗口层读移位方向弄反" hsb_sdram_win.v \
        '((A_r >> shl) | (w_rdata << shr32));' \
        '((A_r << shl) | (w_rdata >> shr32));'

    neg_case nc6 "窗口层写不拆到第二个字（strb_B 恒 0）" hsb_sdram_win.v \
        '(req_we ? (strb_B_c != {(data_digits/8){1'"'"'b0}}) : 1'"'"'b1)' \
        "(req_we ? 1'b0 : 1'b1)"
fi

echo
if [ $RC -eq 0 ]; then echo "==> 全部符合预期"; else echo "==> 有不符合预期的项（见上面 [BAD]）"; fi
exit $RC
