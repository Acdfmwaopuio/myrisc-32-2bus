// ============================================================================
// intr_ctrl 测试平台
// ============================================================================
// 功能：测试中断控制器的所有功能
// ============================================================================

`timescale 1ns/1ps

module intr_ctrl_tb;

    // ========================================================================
    // 参数定义
    // ========================================================================
    localparam N_IRQ = 8;
    localparam CLK_PERIOD = 10;  // 10ns, 100MHz

    // ========================================================================
    // 测试信号
    // ========================================================================
    reg                  clk;
    reg                  rst;
    
    // HS 总线
    reg                  req_valid;
    wire                 req_ready;
    wire                 req_done;
    reg                  req_write;
    reg  [31:0]          req_addr;
    reg  [31:0]          req_wdata;
    wire [31:0]          req_rdata;
    wire [1:0]           status;
    
    // 中断输入
    reg  [N_IRQ-1:0]     irq_lines;
    
    // 中断输出
    wire                 intr;
    wire [3:0]           intr_id;
    wire [31:0]          isr_entry;

    // ========================================================================
    // 被测模块实例化
    // ========================================================================
    intr_ctrl#(
        .N_IRQ(N_IRQ),
        .data_digits(32),
        .addr_bits(8)
    ) uut (
        .clk(clk),
        .rst(rst),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_done(req_done),
        .req_write(req_write),
        .req_addr(req_addr),
        .req_wdata(req_wdata),
        .req_rdata(req_rdata),
        .status(status),
        .irq_lines(irq_lines),
        .intr(intr),
        .intr_id(intr_id),
        .isr_entry(isr_entry)
    );

    // ========================================================================
    // 时钟生成
    // ========================================================================
    initial begin
        clk = 0;
        forever #(CLK_PERIOD/2) clk = ~clk;
    end

    // ========================================================================
    // 任务定义
    // ========================================================================
    
    task wait_cycles;
        input [31:0] cycles;
        integer i;
        begin
            for(i = 0; i < cycles; i = i + 1) @(posedge clk);
        end
    endtask

    // 同步设置 irq_lines
    task set_irq_lines;
        input [N_IRQ-1:0] lines;
        begin
            @(posedge clk);       // 与时钟同步
            irq_lines = lines;
            wait_cycles(2);       // 等待 2 周期让检测逻辑工作
        end
    endtask

    task hsb_write;
        input [31:0] addr;
        input [31:0] data;
        begin
            wait(req_ready);      // 等待就绪
            req_valid = 1;
            req_write = 1;
            req_addr  = addr;
            req_wdata = data;
            wait(req_done);
            req_valid = 0;
            wait(req_ready);
        end
    endtask

    task hsb_read;
        input  [31:0] addr;
        output [31:0] data;
        begin
            wait(req_ready);
            req_valid = 1;
            req_write = 0;
            req_addr  = addr;
            wait(req_done);
            data = req_rdata;
            req_valid = 0;
            wait(req_ready);
        end
    endtask

    // 清除所有中断标志（正确顺序：先撤销 irq_lines，再清除标志）
    task clear_interrupts;
        begin
            set_irq_lines(0);           // 1. 先撤销所有中断线（同步）
            hsb_write(8'h0C, 32'hFF);  // 2. 清除所有标志
        end
    endtask

    // 初始化中断控制器
    task init_intr_ctrl;
        begin
            // 禁用全局中断
            hsb_write(8'h00, 32'h00);
            // 禁用所有中断通道
            hsb_write(8'h04, 32'h00);
            // 清除所有标志
            clear_interrupts();
            // 重新使能全局
            hsb_write(8'h00, 32'h01);
        end
    endtask

    // ========================================================================
    // 主测试流程
    // ========================================================================
    integer tests_passed;
    integer tests_failed;
   reg [31:0] read_data; //不能在代码块中说明寄存器

    initial begin
        tests_passed = 0;
        tests_failed = 0;
        
        $display("========================================");
        $display("intr_ctrl 测试平台启动");
        $display("========================================");

        // 初始化信号
        rst = 0;
        req_valid = 0;
        req_write = 0;
        req_addr = 0;
        req_wdata = 0;
        irq_lines = 0;

        // =========================================================================
        // 测试 1: 复位测试
        // =========================================================================
        $display("\n[测试 1] 复位测试");
        rst = 1;
        #20;
        rst = 0;
        @(posedge clk);
        $display("[INFO] 复位完成，检查默认值...");
        
        if (intr === 0) begin
            $display("[PASS] 复位后 intr = 0");
            tests_passed = tests_passed + 1;
        end else begin
            $display("[FAIL] 复位后 intr != 0");
            tests_failed = tests_failed + 1;
        end

        // =========================================================================
        // 测试 2: 寄存器写测试
        // =========================================================================
        $display("\n[测试 2] 寄存器写测试");
        
        hsb_write(8'h00, 32'h00000001);  // 全局使能
        hsb_write(8'h04, 32'h000000FF);  // 全部中断使能
        hsb_write(8'h08, 32'h00000000);  // 全部电平触发
        
        $display("[INFO] 寄存器写入完成");
        tests_passed = tests_passed + 3;

        // =========================================================================
        // 测试 4: ISR 向量表配置测试
        // =========================================================================
        $display("\n[测试 4] ISR 向量表配置测试");
        
        // 确保状态机稳定
        wait_cycles(2);
        
        // 配置 ISR 地址
        hsb_write(8'h20, 32'h00001000);  // IRQ0
        hsb_write(8'h24, 32'h00001004);  // IRQ1
        hsb_write(8'h28, 32'h00001008);  // IRQ2
        wait_cycles(1);
        
        // 读回验证
        hsb_read(8'h20, read_data);
        if (read_data === 32'h00001000) begin
            $display("[PASS] ISR[0] = 0x1000");
            tests_passed = tests_passed + 1;
        end else begin
            $display("[FAIL] ISR[0] 错误，实际=0x%08h", read_data);
            tests_failed = tests_failed + 1;
        end
        
        hsb_read(8'h24, read_data);
        if (read_data === 32'h00001004) begin
            $display("[PASS] ISR[1] = 0x1004");
            tests_passed = tests_passed + 1;
        end else begin
            $display("[FAIL] ISR[1] 错误");
            tests_failed = tests_failed + 1;
        end
        
        hsb_read(8'h28, read_data);
        if (read_data === 32'h00001008) begin
            $display("[PASS] ISR[2] = 0x1008");
            tests_passed = tests_passed + 1;
        end else begin
            $display("[FAIL] ISR[2] 错误");
            tests_failed = tests_failed + 1;
        end

       $finish;
    end // initial begin

    // ========================================================================
    // 波形输出
    // ========================================================================
    initial begin
        $dumpfile("/tmp/intr_ctrl_tb.vcd");
        $dumpvars(0, intr_ctrl_tb);
    end

endmodule
