//=============================================================================
// pic_probe.c -- 【探针】给 run_pic.sh 用：C 工具链生成的是不是 PC 相对代码
//
// 这个程序**故意只用三类东西**，因为它们覆盖 loadaddr() 的三个调用点：
//   counter  普通全局变量（读写）        -> emit.c 的 Ostorew / Oloadw
//   msg      只读字符串（取地址 + 逐字节读）-> Oloadsb
//   table[]  带初值的全局数组（常量下标）  -> loadcon(CAddr) + 偏移
//
// ⚠ **故意不用**文件作用域初始化的指针（`char *tbl[] = {..}` 这种）。
//   那类写法会被 qbe 核心的 emitdat() 发成 `.quad sym`，也就是**绝对**地址 ——
//   它和"位置无关"是矛盾的（真实 RISC-V 靠动态装载器搬 .data.rel.ro 修它，
//   而我们没有装载器）。**汇编器现在会硬报错拦住它**，不是静默产 0。
//   详见 test-instr/autotest/README.md 的「PIC 的边界」。
//
// ✅ `long long` 全局量（会发成 `.quad <常数>`）**是可以用的** —— 那是常量不是
//   符号。`.quad`/`.short`/`.balign` 的支持与字节序在
//   tools/assembler/test/test_runner.sh 的 test_data_directives 里。
//
// MMIO 用的是常量指针（宏），不涉及符号取址 —— 和 boot/main.c 一个写法。
//=============================================================================

#define ODR  (*(volatile unsigned int *)(-0x800))

int counter;
const char msg[] = "ABC";
int table[4] = { 1, 2, 3, 4 };

int main(void)
{
	counter += msg[0] + table[2];
	ODR = (unsigned)counter;
	return 0;
}
