
module mig_example_top(
    input  wire        CLK100MHZ,
    input  wire        CPU_RESETN,
    output wire [15:0] LED,
    input  wire        UART_TXD_IN,
    output wire        UART_RXD_OUT,

    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0]  ddr2_dqs_n,
    inout  wire [1:0]  ddr2_dqs_p,
    output wire [12:0] ddr2_addr,
    output wire [2:0]  ddr2_ba,
    output wire        ddr2_ras_n,
    output wire        ddr2_cas_n,
    output wire        ddr2_we_n,
    output wire        ddr2_ck_p,
    output wire        ddr2_ck_n,
    output wire        ddr2_cke,
    output wire        ddr2_cs_n,
    output wire [1:0]  ddr2_dm,
    output wire        ddr2_odt
);

    wire clk_cpu, clk_mem, pll_locked;
    pll pll1 (
        .locked(pll_locked),
        .clk_in(CLK100MHZ),
        .clk_mem(clk_mem),
        .clk_cpu(clk_cpu)
    );

    reg [31:0] rst_stretch = 32'hFFFF_FFFF;
    wire reset_req_n = CPU_RESETN & pll_locked;
    wire rst_n;

    always @(posedge clk_cpu)
        rst_stretch <= {reset_req_n, rst_stretch[31:1]};
    assign rst_n = reset_req_n & (&rst_stretch);

    wire [63:0] mem_d_from_ram, mem_d_to_ram;
    wire [27:0] mem_addr;
    wire [1:0] mem_transaction_width;
    wire mem_wstrobe, mem_rstrobe;
    wire mem_transaction_complete, mem_ready, mem_calib_done;

    mem_example mem_ex (
        .clk_mem(clk_mem),
        .rst_n(rst_n),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba),
        .ddr2_cas_n(ddr2_cas_n), .ddr2_ck_n(ddr2_ck_n),
        .ddr2_ck_p(ddr2_ck_p), .ddr2_cke(ddr2_cke),
        .ddr2_ras_n(ddr2_ras_n), .ddr2_we_n(ddr2_we_n),
        .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n),
        .ddr2_dqs_p(ddr2_dqs_p), .ddr2_cs_n(ddr2_cs_n),
        .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .cpu_clk(clk_cpu),
        .addr(mem_addr), .width(mem_transaction_width),
        .data_in(mem_d_to_ram), .data_out(mem_d_from_ram),
        .rstrobe(mem_rstrobe), .wstrobe(mem_wstrobe),
        .transaction_complete(mem_transaction_complete),
        .ready(mem_ready), .calib_done(mem_calib_done)
    );

    uart_ddr2_bridge #(
        .CLK_FREQ_HZ(66_000_000),
        .BAUD_RATE(115_200),
        .MAX_BYTES(248),
        .SETTLE_CYCLES(64)
    ) u_bridge (
        .clk(clk_cpu), .rst_n(rst_n),
        .rxd(UART_TXD_IN), .txd(UART_RXD_OUT),
        .mem_addr(mem_addr), .mem_width(mem_transaction_width),
        .mem_data_in(mem_d_to_ram), .mem_data_out(mem_d_from_ram),
        .mem_wstrobe(mem_wstrobe), .mem_rstrobe(mem_rstrobe),
        .mem_transaction_complete(mem_transaction_complete),
        .mem_ready(mem_ready), .mem_calib_done(mem_calib_done),
        .led_busy(LED[0]), .led_error(LED[1])
    );

    assign LED[2]    = mem_calib_done;
    assign LED[3]    = mem_ready;
    assign LED[15:4] = 12'b0;
    
endmodule
