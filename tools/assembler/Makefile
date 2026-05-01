# MyRISC-32 Assembler Makefile
#
# 目录结构:
#   .          - Makefile
#   src/       - 源代码 (.c/.h)
#   build/     - 对象文件 (.o)
#   bin/       - 可执行文件
#   test/      - 测试文件 (.asm) 和测试输出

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
LEXER_TEST = $(BIN_DIR)/lexer_test
PARSER_TEST = $(BIN_DIR)/parser_test
INSTRUCT_TEST = $(BIN_DIR)/instruct_test

# 默认目标
all: $(LEXER_TEST) $(PARSER_TEST) $(INSTRUCT_TEST)

# 链接可执行文件（测试代码在 .c 中，需要重新编译）
$(LEXER_TEST): $(SRC_DIR)/lexer.c $(SRC_DIR)/instruct_def.c
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -Dtest_lexer -o $@ $^

$(PARSER_TEST): $(SRC_DIR)/parser.c $(SRC_DIR)/lexer.c $(SRC_DIR)/instruct_def.c
	@mkdir -p $(BIN_DIR)
	$(CC) $(CFLAGS) -Dtest_parser -o $@ $^

$(INSTRUCT_TEST): $(SRC_DIR)/test_instruct.c $(SRC_DIR)/instruct_def.c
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
test: $(LEXER_TEST) test/test.asm
	./$(LEXER_TEST) -i test/test.asm

test_parser: $(PARSER_TEST) test/test_at.asm
	./$(PARSER_TEST) -i test/test_at.asm -o test/test_at.bin
	od -A x -t x1z test/test_at.bin

test_instruct: $(INSTRUCT_TEST)
	./$(INSTRUCT_TEST)

test_hex: $(PARSER_TEST) test/test_verilog.asm
	./$(PARSER_TEST) -i test/test_verilog.asm -o test/test_verilog.hex -f hex
	cat test/test_verilog.hex

# 清理
clean:
	rm -rf $(BUILD_DIR) $(BIN_DIR)
	rm -f test/*.tok.txt test/*.bin test/*.hex

# 伪目标
.PHONY: all clean test test_parser test_hex
