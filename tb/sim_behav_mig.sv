`timescale 1ns/1ps

// Behavioral MIG 7 Series (2:1 mode, 64-bit UI, 128-bit / 16-byte BL8) for simulation ONLY.
module mig (
    output wire [12:0] ddr2_addr,
    output wire [2:0]  ddr2_ba,
    output wire        ddr2_cas_n,
    output wire [0:0]  ddr2_ck_n,
    output wire [0:0]  ddr2_ck_p,
    output wire [0:0]  ddr2_cke,
    output wire        ddr2_ras_n,
    output wire        ddr2_we_n,
    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0]  ddr2_dqs_n,
    inout  wire [1:0]  ddr2_dqs_p,
    output reg         init_calib_complete,

    output wire [0:0]  ddr2_cs_n,
    output wire [1:0]  ddr2_dm,
    output wire [0:0]  ddr2_odt,

    input  wire [26:0] app_addr,
    input  wire [2:0]  app_cmd,
    input  wire        app_en,
    input  wire [63:0] app_wdf_data,
    input  wire        app_wdf_end,
    input  wire        app_wdf_wren,
    output reg  [63:0] app_rd_data,
    output reg         app_rd_data_end,
    output reg         app_rd_data_valid,
    output reg         app_rdy,
    output reg         app_wdf_rdy,
    input  wire        app_sr_req,
    input  wire        app_ref_req,
    input  wire        app_zq_req,
    output wire        app_sr_active,
    output wire        app_ref_ack,
    output wire        app_zq_ack,
    output reg         ui_clk,
    output reg         ui_clk_sync_rst,
    input  wire [7:0]  app_wdf_mask,
    input  wire        sys_clk_i,
    input  wire        sys_rst
);

    assign ddr2_addr     = 13'd0;
    assign ddr2_ba       = 3'd0;
    assign ddr2_cas_n    = 1'b1;
    assign ddr2_ck_n     = 1'b1;
    assign ddr2_ck_p     = 1'b0;
    assign ddr2_cke      = 1'b0;
    assign ddr2_ras_n    = 1'b1;
    assign ddr2_we_n     = 1'b1;
    assign ddr2_cs_n     = 1'b1;
    assign ddr2_dm       = 2'b00;
    assign ddr2_odt      = 1'b0;
    assign app_sr_active = 1'b0;
    assign app_ref_ack   = 1'b0;
    assign app_zq_ack    = 1'b0;

    // 162.5 MHz asynchronous ui_clk (~6.154 ns period)
    initial ui_clk = 1'b0;
    always #3.077 ui_clk = ~ui_clk;

    // Backing store: 16 KB (1024 x 16-byte BL8 bursts) - covers test addresses 0x0000..0x3FFF
    localparam int NUM_BURSTS = 1024;
    reg [127:0] mem_array [0:NUM_BURSTS-1];

    integer idx, b;
    initial begin
        for (idx = 0; idx < NUM_BURSTS; idx = idx + 1)
            mem_array[idx] = 128'hDEAD_BEEF_CAFE_BABE_1122_3344_5566_7788;
    end

    // Reset & calibration sequence
    reg [7:0] rst_cnt;
    always @(posedge ui_clk or negedge sys_rst) begin
        if (!sys_rst) begin
            ui_clk_sync_rst     <= 1'b1;
            init_calib_complete <= 1'b0;
            rst_cnt             <= 8'd0;
        end else begin
            if (rst_cnt < 8'd20) begin
                rst_cnt             <= rst_cnt + 8'd1;
                ui_clk_sync_rst     <= 1'b1;
                init_calib_complete <= 1'b0;
            end else if (rst_cnt < 8'd40) begin
                rst_cnt             <= rst_cnt + 8'd1;
                ui_clk_sync_rst     <= 1'b0;
                init_calib_complete <= 1'b0;
            end else begin
                ui_clk_sync_rst     <= 1'b0;
                init_calib_complete <= 1'b1;
            end
        end
    end

    // Pseudo-random LFSR to inject realistic MIG app_rdy & app_wdf_rdy stalls
    reg [15:0] lfsr;
    always @(posedge ui_clk) begin
        if (ui_clk_sync_rst) begin
            lfsr        <= 16'hACE1;
            app_rdy     <= 1'b0;
            app_wdf_rdy <= 1'b0;
        end else begin
            lfsr        <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            app_rdy     <= init_calib_complete && (lfsr[2:0] != 3'b000);
            app_wdf_rdy <= init_calib_complete && (lfsr[5:3] != 3'b000);
        end
    end

    // Pending write state
    reg        wr_cmd_pending;
    reg [23:0] wr_burst_idx;
    reg        wr_beat_idx;
    reg [63:0] wr_beat0_data;
    reg [7:0]  wr_beat0_mask;

    // Pending read pipeline (10 ui_clk cycles latency)
    reg        rd_pending;
    reg [23:0] rd_burst_idx;
    reg [3:0]  rd_delay_cnt;
    reg        rd_sending_beat1;

    always @(posedge ui_clk) begin
        if (ui_clk_sync_rst) begin
            wr_cmd_pending    <= 1'b0;
            wr_burst_idx      <= 24'd0;
            wr_beat_idx       <= 1'b0;
            wr_beat0_data     <= 64'd0;
            wr_beat0_mask     <= 8'hFF;
            rd_pending        <= 1'b0;
            rd_burst_idx      <= 24'd0;
            rd_delay_cnt      <= 4'd0;
            rd_sending_beat1  <= 1'b0;
            app_rd_data       <= 64'd0;
            app_rd_data_valid <= 1'b0;
            app_rd_data_end   <= 1'b0;
        end else begin
            app_rd_data_valid <= 1'b0;
            app_rd_data_end   <= 1'b0;

            // Accept commands
            if (app_en && app_rdy) begin
                if (app_addr[2:0] !== 3'b000) begin
                    $error("[%0t] MIG BFM ERROR: Non-BL8-aligned app_addr=0x%07h (app_addr[2:0]=%b must be 000!)",
                           $time, app_addr, app_addr[2:0]);
                end
                if (app_cmd == 3'b000) begin
                    wr_cmd_pending <= 1'b1;
                    wr_burst_idx   <= app_addr[26:3];
                end else if (app_cmd == 3'b001) begin
                    rd_pending   <= 1'b1;
                    rd_burst_idx <= app_addr[26:3];
                    rd_delay_cnt <= 4'd8;
                end
            end

            // Accept 2-beat write data with per-byte masking
            if (app_wdf_wren && app_wdf_rdy) begin
                if (!wr_beat_idx) begin
                    if (app_wdf_end !== 1'b0)
                        $error("[%0t] MIG BFM ERROR: app_wdf_end=1 on Beat 0!", $time);
                    wr_beat0_data <= app_wdf_data;
                    wr_beat0_mask <= app_wdf_mask;
                    wr_beat_idx   <= 1'b1;
                end else begin
                    if (app_wdf_end !== 1'b1)
                        $error("[%0t] MIG BFM ERROR: app_wdf_end=0 on Beat 1!", $time);
                    if (!wr_cmd_pending)
                        $error("[%0t] MIG BFM ERROR: Write data without WRITE command!", $time);

                    // Commit masked Beat 0 (lower 64 bits) and Beat 1 (upper 64 bits)
                    for (b = 0; b < 8; b = b + 1) begin
                        if (!wr_beat0_mask[b])
                            mem_array[wr_burst_idx % NUM_BURSTS][b*8 +: 8] <= wr_beat0_data[b*8 +: 8];
                        if (!app_wdf_mask[b])
                            mem_array[wr_burst_idx % NUM_BURSTS][(b+8)*8 +: 8] <= app_wdf_data[b*8 +: 8];
                    end
                    wr_beat_idx    <= 1'b0;
                    wr_cmd_pending <= 1'b0;
                end
            end

            // Return 2-beat read data
            if (rd_sending_beat1) begin
                app_rd_data       <= mem_array[rd_burst_idx % NUM_BURSTS][127:64];
                app_rd_data_valid <= 1'b1;
                app_rd_data_end   <= 1'b1;
                rd_sending_beat1  <= 1'b0;
            end else if (rd_pending) begin
                if (rd_delay_cnt == 4'd0) begin
                    app_rd_data       <= mem_array[rd_burst_idx % NUM_BURSTS][63:0];
                    app_rd_data_valid <= 1'b1;
                    app_rd_data_end   <= 1'b0;
                    rd_pending        <= 1'b0;
                    rd_sending_beat1  <= 1'b1;
                end else begin
                    rd_delay_cnt <= rd_delay_cnt - 4'd1;
                end
            end
        end
    end
endmodule