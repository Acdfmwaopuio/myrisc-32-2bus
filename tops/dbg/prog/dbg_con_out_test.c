#include "stdint.h"
#include "dbg-con/dbg_con.h"
/*
  手动编译教程,不要改
  0 来到项目根目录
  #1 IR生成
  ./tools/cproc-qbe-cc/cproc/cproc tops/dbg/prog/dbg_con_out_test.c -o /tmp/main.ssa -emit-qbe -I devices -I stdlib
  #2 汇编代码生成：
  ./tools/cproc-qbe-cc/qbe-1.2/qbe /tmp/main.ssa -o /tmp/main.asm
  #3 编译汇编代码.
  ./tools/assembler/bin/myrisc32-none-abi-as tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s /tmp/main.asm devices/dbg-con/dbg_con.s -o /tmp/main.hex -f hex
  #4 debugger, 上机
  python3 tops/dbg/myrisc32-none-abi-dbg.py
  l /tmp/main.hex; rs
 */
void main()
{
     const uint32_t __reload = 562500; //软件1s延迟
     while(1)
     {
	  uint32_t delay = __reload;
	  dbg_puts("hello world \n\r");
	  while(delay--);
     }
}
