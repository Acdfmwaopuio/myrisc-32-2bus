module hsb_timer#(
    parameter 
        id = 0,              // 定时器 ID（用于中断号）
        addr_bits = 16,      // 地址宽度
        data_bits = 16,      // 计数器宽度
        data_digits = 32     // 总线数据宽度
)(
    input wire               clk, rst,

    // handshake bus（与 hsbc_ram 风格一致）
    input wire               req_valid,     // 请求有效
    output wire              req_ready,     // 准备好接收请求
    output wire              req_done,      // 传输完成脉冲
    
    input wire               req_write,     // 写使能，低电平读取
    input wire [data_digits - 1:0] req_addr,    // 寄存器地址
    input wire [data_digits - 1:0] req_wdata,  // 写数据
    output reg  [data_digits - 1:0] req_rdata, // 读数据
    output reg  [1:0]        status,        // 状态机状态

    // 中断输出（连接到 intr_ctrl）
    output wire              ovf,           // 溢出中断
    output wire              cmp_match      // 比较匹配中断（可选）
);

    //=============================================================
    // 寄存器映射（每个定时器占用 4 个寄存器地址）
    //=============================================================
    // 偏移 0x0: CTRL  - 控制寄存器
    // 偏移 0x1: RELOAD - 重载值
    // 偏移 0x2: COUNT  - 当前计数值（只读）
    // 偏移 0x3: CMP    - 比较值（可选）
    
    localparam 
        REG_CTRL   = 0,
        REG_RELOAD = 1,
        REG_COUNT  = 2,
        REG_CMP    = 3;

    //=============================================================
    // 内部寄存器
    //=============================================================
    reg [data_bits - 1:0] count;      // 计数器
    reg [data_bits - 1:0] reload_val; // 重载值
    reg [data_bits - 1:0] cmp_val;    // 比较值
    reg [1:0]             ctrl;       // 控制寄存器
    reg                   ovf_flag;   // 溢出标志
    reg                   cmp_flag;   // 比较标志

    // 控制位定义
    wire en       = ctrl[0];  // 定时器使能
    wire auto_rld = ctrl[1];  // 自动重载

    //=============================================================
    // 中断输出
    //=============================================================
    assign ovf      = ovf_flag;
    assign cmp_match = cmp_flag;

    //=============================================================
    // 状态机（与 hsbc_ram 风格一致）
    //=============================================================
    parameter st_ready = 0,
              st_wait_fin = 1;

    assign req_ready = (status == st_ready);
    assign req_done  = (status == st_wait_fin);

    //=============================================================
    // 寄存器读写逻辑
    //=============================================================
    always@(posedge clk) begin
        case(status)
            st_ready: if(req_valid) begin
                if(req_write) begin
                    // 写操作
                    case(req_addr[1:0])
                        REG_CTRL:   ctrl       <= req_wdata[1:0];
                        REG_RELOAD: reload_val <= req_wdata[data_bits - 1:0];
                        REG_CMP:    cmp_val    <= req_wdata[data_bits - 1:0];
                        // REG_COUNT 只读，写入忽略
                    endcase
                end else begin
                    // 读操作
                    case(req_addr[1:0])
                        REG_CTRL:   req_rdata <= {30'd0, ctrl};
                        REG_RELOAD: req_rdata <= {16'd0, reload_val};
                        REG_COUNT:  req_rdata <= {16'd0, count};
                        REG_CMP:    req_rdata <= {16'd0, cmp_val};
                        default:    req_rdata <= 0;
                    endcase
                end
                status <= st_wait_fin;
            end

            st_wait_fin: if(!req_valid) begin
                status <= st_ready;
                req_rdata <= 0;
            end

            default: status <= st_ready;
        endcase
    end

    //=============================================================
    // 计数器逻辑
    //=============================================================
    always@(posedge clk) begin
        if(rst) begin
            count    <= 0;
            ovf_flag <= 0;
            cmp_flag <= 0;
        end else begin
            // 清除标志（软件写 1 清除，通过总线写 REG_CTRL 高位）
            if(ctrl[2]) ovf_flag <= 0;  // 写位 2 清除溢出标志
            if(ctrl[3]) cmp_flag <= 0;  // 写位 3 清除比较标志

            // 计数器递增
            if(en) begin
                if(count == reload_val) begin
                    count <= 0;
                    ovf_flag <= 1;  // 溢出脉冲
                end else begin
                    count <= count + 1;
                end

                // 比较匹配检测
                if(count == cmp_val) begin
                    cmp_flag <= 1;
                end
            end
        end
    end

    //=============================================================
    // 复位任务（与 hsbc_ram 风格一致）
    //=============================================================
    task reset;
        begin
            $display("reset timer %d ...", id);
            count    <= 0;
            reload_val <= 0;
            cmp_val  <= 0;
            ctrl     <= 0;
            ovf_flag <= 0;
            cmp_flag <= 0;
            status   <= 0;
            req_rdata <= 0;
        end
    endtask

    always@(posedge clk)
        if(rst) begin
            reset;
        end

endmodule // timer
