// MIG 2:1 (64-bit UI x 2 beats = 128-bit / 16-byte BL8 burst) wrapper.
// Interface expects an 8-byte aligned BYTE address on addr[26:0]:
//   - addr[26:4] selects the 16-byte DDR2 BL8 burst -> app_addr = {1'b0, addr[26:4], 3'b000}
//   - addr[3]    selects the 64-bit half within the burst:
//                  0 = lower 8 bytes (Beat 0)
//                  1 = upper 8 bytes (Beat 1)
//   - addr[2:0]  must be 3'b000 (8-byte aligned).
// All 128 MB of DDR2 are usable with zero aliasing and proper app_wdf_rdy backpressure.

`include "io_def.vh"

module mem_example(
    input  wire        clk_mem,
    input  wire        rst_n,

    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0]  ddr2_dqs_n,
    inout  wire [1:0]  ddr2_dqs_p,
    output wire [12:0] ddr2_addr,
    output wire [2:0]  ddr2_ba,
    output wire        ddr2_ras_n,
    output wire        ddr2_cas_n,
    output wire        ddr2_we_n,
    output wire [0:0]  ddr2_ck_p,
    output wire [0:0]  ddr2_ck_n,
    output wire [0:0]  ddr2_cke,
    output wire [0:0]  ddr2_cs_n,
    output wire [1:0]  ddr2_dm,
    output wire [0:0]  ddr2_odt,

    input  wire        cpu_clk,
    input  wire [27:0] addr,       // 8-byte aligned byte address
    input  wire [1:0]  width,      // kept for port compatibility (64-bit transfers)
    input  wire [63:0] data_in,
    output reg  [63:0] data_out,
    input  wire        rstrobe,
    input  wire        wstrobe,
    output wire        transaction_complete,
    output wire        ready,
    output wire        calib_done
);

    wire        ui_clk, ui_clk_sync_rst;
    reg  [2:0]  mem_cmd;
    reg         mem_en;
    wire        mem_rdy;

    wire        mem_rd_data_end, mem_rd_data_valid;
    wire [63:0] mem_rd_data;

    reg  [63:0] mem_wdf_data;
    reg         mem_wdf_end, mem_wdf_wren;
    reg  [7:0]  mem_wdf_mask;
    wire        mem_wdf_rdy;
    wire        init_calib_ui;

    // Latched request fields in ui_clk domain
    reg  [26:0] req_byte_addr;
    reg  [63:0] req_wdata;

    // Always 8-word (16-byte) BL8 aligned for MIG 7 Series 16-bit DDR2
    wire [26:0] aligned_app_addr = {1'b0, req_byte_addr[26:4], 3'b000};
    wire        req_upper_half   = req_byte_addr[3];

    mig mig1 (
        .ddr2_addr           (ddr2_addr),
        .ddr2_ba             (ddr2_ba),
        .ddr2_cas_n          (ddr2_cas_n),
        .ddr2_ck_n           (ddr2_ck_n),
        .ddr2_ck_p           (ddr2_ck_p),
        .ddr2_cke            (ddr2_cke),
        .ddr2_ras_n          (ddr2_ras_n),
        .ddr2_we_n           (ddr2_we_n),
        .ddr2_dq             (ddr2_dq),
        .ddr2_dqs_n          (ddr2_dqs_n),
        .ddr2_dqs_p          (ddr2_dqs_p),
        .init_calib_complete (init_calib_ui),

        .ddr2_cs_n           (ddr2_cs_n),
        .ddr2_dm             (ddr2_dm),
        .ddr2_odt            (ddr2_odt),

        .app_addr            (aligned_app_addr),
        .app_cmd             (mem_cmd),
        .app_en              (mem_en),
        .app_wdf_data        (mem_wdf_data),
        .app_wdf_end         (mem_wdf_end),
        .app_wdf_wren        (mem_wdf_wren),
        .app_rd_data         (mem_rd_data),
        .app_rd_data_end     (mem_rd_data_end),
        .app_rd_data_valid   (mem_rd_data_valid),
        .app_rdy             (mem_rdy),
        .app_wdf_rdy         (mem_wdf_rdy),
        .app_sr_req          (1'b0),
        .app_ref_req         (1'b0),
        .app_zq_req          (1'b0),
        .app_sr_active       (),
        .app_ref_ack         (),
        .app_zq_ack          (),
        .ui_clk              (ui_clk),
        .ui_clk_sync_rst     (ui_clk_sync_rst),

        .app_wdf_mask        (mem_wdf_mask),

        .sys_clk_i           (clk_mem),
        .sys_rst             (rst_n)
    );

    // Clock-domain crossing synchronizers
    wire rstrobe_sync, wstrobe_sync;
    reg  complete;

    flag_sync rs_sync (
        .a_rst_n (rst_n),
        .a_clk   (cpu_clk),
        .a_flag  (rstrobe),
        .b_rst_n (~ui_clk_sync_rst),
        .b_clk   (ui_clk),
        .b_flag  (rstrobe_sync)
    );

    flag_sync ws_sync (
        .a_rst_n (rst_n),
        .a_clk   (cpu_clk),
        .a_flag  (wstrobe),
        .b_rst_n (~ui_clk_sync_rst),
        .b_clk   (ui_clk),
        .b_flag  (wstrobe_sync)
    );

    flag_sync complete_sync (
        .a_rst_n (~ui_clk_sync_rst),
        .a_clk   (ui_clk),
        .a_flag  (complete),
        .b_rst_n (rst_n),
        .b_clk   (cpu_clk),
        .b_flag  (transaction_complete)
    );

    ff_sync ready_sync (
        .clk      (cpu_clk),
        .rst_p    (~rst_n),
        .in_async (~ui_clk_sync_rst),
        .out      (ready)
    );

    ff_sync calib_sync (
        .clk      (cpu_clk),
        .rst_p    (~rst_n),
        .in_async (init_calib_ui),
        .out      (calib_done)
    );

    localparam [2:0] STATE_IDLE     = 3'd0;
    localparam [2:0] STATE_WR_CMD   = 3'd1;
    localparam [2:0] STATE_WR_BEAT0 = 3'd2;
    localparam [2:0] STATE_WR_BEAT1 = 3'd3;
    localparam [2:0] STATE_RD_CMD   = 3'd4;
    localparam [2:0] STATE_RD_WAIT  = 3'd5;

    localparam [2:0] CMD_WRITE = 3'b000;
    localparam [2:0] CMD_READ  = 3'b001;

    reg [2:0] state;

    always @(posedge ui_clk) begin
        if (ui_clk_sync_rst) begin
            state         <= STATE_IDLE;
            complete      <= 1'b0;
            mem_en        <= 1'b0;
            mem_cmd       <= CMD_WRITE;
            mem_wdf_wren  <= 1'b0;
            mem_wdf_end   <= 1'b0;
            mem_wdf_mask  <= 8'hFF;
            mem_wdf_data  <= 64'h0;
            req_byte_addr <= 27'h0;
            req_wdata     <= 64'h0;
            data_out      <= 64'h0;
        end else begin
            complete <= 1'b0;

            case (state)
                STATE_IDLE: begin
                    mem_en       <= 1'b0;
                    mem_wdf_wren <= 1'b0;
                    mem_wdf_end  <= 1'b0;

                    if (wstrobe_sync) begin
                        req_byte_addr <= addr[26:0];
                        req_wdata     <= data_in;
                        mem_cmd       <= CMD_WRITE;
                        mem_en        <= 1'b1;
                        state         <= STATE_WR_CMD;
                    end else if (rstrobe_sync) begin
                        req_byte_addr <= addr[26:0];
                        mem_cmd       <= CMD_READ;
                        mem_en        <= 1'b1;
                        state         <= STATE_RD_CMD;
                    end
                end

                // Hold WRITE command until MIG accepts it (app_en && app_rdy)
                STATE_WR_CMD: begin
                    if (mem_rdy) begin
                        mem_en <= 1'b0;
                        // Present Beat 0 (lower 64 bits of 16-byte BL8 burst)
                        if (!req_upper_half) begin
                            mem_wdf_data <= req_wdata;
                            mem_wdf_mask <= 8'h00; // write bytes 0..7
                        end else begin
                            mem_wdf_data <= 64'h0;
                            mem_wdf_mask <= 8'hFF; // preserve bytes 0..7
                        end
                        mem_wdf_wren <= 1'b1;
                        mem_wdf_end  <= 1'b0;
                        state        <= STATE_WR_BEAT0;
                    end
                end

                // Hold Beat 0 until MIG actually accepts it (app_wdf_wren && app_wdf_rdy)
                STATE_WR_BEAT0: begin
                    if (mem_wdf_rdy) begin
                        // Present Beat 1 (upper 64 bits of 16-byte BL8 burst)
                        if (!req_upper_half) begin
                            mem_wdf_data <= 64'h0;
                            mem_wdf_mask <= 8'hFF; // preserve bytes 8..15
                        end else begin
                            mem_wdf_data <= req_wdata;
                            mem_wdf_mask <= 8'h00; // write bytes 8..15
                        end
                        mem_wdf_wren <= 1'b1;
                        mem_wdf_end  <= 1'b1;
                        state        <= STATE_WR_BEAT1;
                    end
                end

                // Hold Beat 1 until MIG actually accepts it before asserting complete
                STATE_WR_BEAT1: begin
                    if (mem_wdf_rdy) begin
                        mem_wdf_wren <= 1'b0;
                        mem_wdf_end  <= 1'b0;
                        complete     <= 1'b1;
                        state        <= STATE_IDLE;
                    end
                end

                // Hold READ command until MIG accepts it
                STATE_RD_CMD: begin
                    if (mem_rdy) begin
                        mem_en <= 1'b0;
                        state  <= STATE_RD_WAIT;
                    end
                end

                // Capture requested 64-bit half and always drain both beats of BL8 burst
                STATE_RD_WAIT: begin
                    if (mem_rd_data_valid) begin
                        if (!mem_rd_data_end && !req_upper_half) begin
                            data_out <= mem_rd_data; // Beat 0 = lower 8 bytes
                        end else if (mem_rd_data_end && req_upper_half) begin
                            data_out <= mem_rd_data; // Beat 1 = upper 8 bytes
                        end

                        if (mem_rd_data_end) begin
                            complete <= 1'b1;
                            state    <= STATE_IDLE;
                        end
                    end
                end

                default: state <= STATE_IDLE;
            endcase
        end
    end
endmodule