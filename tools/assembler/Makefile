# MyRISC-32 Assembler Makefile
#
# 目录结构:
#   .          - Makefile
#   src/       - 源代码 (.c/.h)
#   build/     - 对象文件 (.o)
#   bin/       - 可执行文件
#   test/      - 测试文件 (.asm) 和测试输出
#   doc/       - 设计文档

CC = gcc
CFLAGS = -Wall -Wextra -std=c11 -I src

# 目录
SRC_DIR = src
BUILD_DIR = build
BIN_DIR = bin

# 源文件
SRCS = $(wildcard $(SRC_DIR)/*.c)
OBJS = $(patsubst $(SRC_DIR)/%.c,$(BUILD_DIR)/%.o,$(SRCS))

# 可执行文件
AS = $(BIN_DIR)/myrisc32-none-abi-as
LD = $(BIN_DIR)/myrisc32-none-abi-ld
LEXER_TEST = $(BIN_DIR)/lexer_test
INSTRUCT_TEST = $(BIN_DIR)/instruct_test

# 公共层：目标代码数据结构 + .mo 读写 + 链接核心
OBJCOMMON = $(BUILD_DIR)/object.o $(BUILD_DIR)/object_json.o $(BUILD_DIR)/ldcore.o

# 默认目标
all: $(AS) $(LD)

# 链接汇编器
$(AS): $(BUILD_DIR)/main.o $(BUILD_DIR)/parser.o $(BUILD_DIR)/lexer.o $(BUILD_DIR)/instruct_def.o $(BUILD_DIR)/preprocessor.o $(BUILD_DIR)/disassembler.o $(OBJCOMMON)
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -o $@ $^

# 链接器：不需要汇编器前端，但要 instruct_def 的指令表（回填要看编码格式）
$(LD): $(BUILD_DIR)/ldmain.o $(OBJCOMMON) $(BUILD_DIR)/instruct_def.o
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -o $@ $^

# 链接词法分析器测试
$(LEXER_TEST): $(SRC_DIR)/lexer.c $(SRC_DIR)/instruct_def.c
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -Dtest_lexer -o $@ $^

# 链接指令表测试
# 一并编进 assemble_api.c：asm_encode() 是 LIBASM 对外的编码入口，和指令表
# 同源 —— 表里加一条指令，两边的编码就得一起被钉住（CSR 家族就是这样）。
$(INSTRUCT_TEST): $(SRC_DIR)/test_instruct.c $(SRC_DIR)/instruct_def.c $(SRC_DIR)/assemble_api.c
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -o $@ $^

# 编译对象文件
$(BUILD_DIR)/%.o: $(SRC_DIR)/%.c $(SRC_DIR)/%.h
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: $(SRC_DIR)/%.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) -c -o $@ $<

# 测试
test_as: $(AS) test/test.asm
	./$(AS) -i test/test.asm -o /tmp/test.bin

test_all: $(AS)
	./$(AS) -i test/test_all_insns.asm -o /tmp/test_all.hex -f hex
	@echo "=== test_all_insns.hex ==="
	cat /tmp/test_all.hex

test_hex: $(AS) test/test_verilog.asm
	./$(AS) -i test/test_verilog.asm -o test/test_verilog.hex -f hex
	cat test/test_verilog.hex

test_lexer: $(LEXER_TEST) test/test.asm
	./$(LEXER_TEST) -i test/test.asm

test_instruct: $(INSTRUCT_TEST)
	./$(INSTRUCT_TEST)

# 静态库（供 TCC inline asm 后端链接）
LIBASM = $(BUILD_DIR)/libmyrisc32asm.a
$(LIBASM): assemble_api instruct_def
	$(AR) rcs $@ $(BUILD_DIR)/assemble_api.o $(BUILD_DIR)/instruct_def.o

# 库用对象文件（独立编译，无 -Dtest_xxx 等额外定义）
assemble_api: $(BUILD_DIR)/assemble_api.o
instruct_def: $(BUILD_DIR)/instruct_def.o

# 清理
clean:
	rm -rf $(BUILD_DIR) $(BIN_DIR)
	rm -f test/*.tok.txt test/*.bin test/*.hex

# 伪目标
.PHONY: all clean test_as test_all test_hex test_lexer test_instruct assemble_api instruct_def
