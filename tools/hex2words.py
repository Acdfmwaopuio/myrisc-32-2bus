#!/usr/bin/env python3
"""hex2words.py -- 字节级 hex 转成 32 位字级 hex（宽 RAM 的 $readmemh 用）

背景：汇编器 -f hex 输出的是**字节**粒度的 hex（每个非 @ 行一个字节），
     旧 virt_sram 是字节数组所以能直接 $readmemh 进去；
     新的 wide_ram 是 `reg [31:0] mem []` 字数组，$readmemh 会把每行当成
     一个 32 位字，所以必须先转成字级 hex。

输入：
    @00000000
    1F          <- 字节地址 0
    13          <- 字节地址 1
    02
    00
    @00000020  <- 支持稀疏的 @ADDR 记录（.org 造成的空洞）
    ...

输出：
    @00000000
    00021F13    <- {b3,b2,b1,b0}，与 RTL 里的小端拼装一致
    @00000008
    ...

用法：python3 tools/hex2words.py <in.hex> <out.hex>
      退出码 0 = 成功
"""

import sys


def parse_bytes(path):
    """返回 {字节地址: 值}；支持 @ADDR 记录与 // 注释"""
    data = {}
    addr = 0
    with open(path) as f:
        for line in f:
            line = line.split("//")[0].strip()
            if not line:
                continue
            if line.startswith("@"):
                addr = int(line[1:], 16)
                continue
            data[addr] = int(line, 16) & 0xFF
            addr += 1
    return data


def main():
    if len(sys.argv) != 3:
        sys.stderr.write(__doc__)
        return 1

    src, dst = sys.argv[1], sys.argv[2]
    data = parse_bytes(src)

    # 按字分组：字内第 k 个字节 -> bit[8k+7 : 8k]（小端，与 RTL 一致）
    words = {}
    for a, b in data.items():
        w = a >> 2
        words[w] = words.get(w, 0) | (b << (8 * (a & 3)))

    with open(dst, "w") as f:
        f.write("// 由 tools/hex2words.py 生成：字节级 hex -> 32 位字级 hex\n")
        f.write("// 共 %d 个字节 -> %d 个字\n\n" % (len(data), len(words)))
        for w in sorted(words):
            f.write("@%08X\n%08X\n" % (w, words[w]))

    sys.stderr.write("hex2words: %s -> %s （%d 字节 / %d 字）\n"
                     % (src, dst, len(data), len(words)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
