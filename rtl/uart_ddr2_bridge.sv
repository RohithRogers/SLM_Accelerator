`include "io_def.vh"

// UART <-> DDR2 bridge.
// Packet format:
//   WRITE: 'W' + 24-bit byte address (MSB first) + 8-bit length + payload
//   READ : 'R' + 24-bit byte address (MSB first) + 8-bit length
//
// Length: 8..248 bytes, multiple of 8. Address: 8-byte aligned byte address.
// Passes true 8-byte aligned byte addresses to mem_example.

module uart_ddr2_bridge #(
    parameter integer CLK_FREQ_HZ   = 66_000_000,
    parameter integer BAUD_RATE     = 115_200,
    parameter integer MAX_BYTES     = 248,
    parameter integer SETTLE_CYCLES = 16
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        rxd,
    output logic        txd,

    output logic [27:0] mem_addr,
    output logic [1:0]  mem_width,
    output logic [63:0] mem_data_in,
    input  logic [63:0] mem_data_out,
    output logic        mem_wstrobe,
    output logic        mem_rstrobe,
    input  logic        mem_transaction_complete,
    input  logic        mem_ready,
    input  logic        mem_calib_done,

    output logic        led_busy,
    output logic        led_error
);

    localparam integer MAX_CHUNKS = MAX_BYTES / 8;

    logic [7:0] rx_data, tx_data;
    logic       rx_valid, tx_start, tx_busy;

    uart_rx #(.CLK_FREQ_HZ(CLK_FREQ_HZ), .BAUD_RATE(BAUD_RATE)) u_rx (
        .clk(clk), .rst_n(rst_n), .rxd(rxd),
        .rx_data(rx_data), .rx_valid(rx_valid)
    );

    uart_tx #(.CLK_FREQ_HZ(CLK_FREQ_HZ), .BAUD_RATE(BAUD_RATE)) u_tx (
        .clk(clk), .rst_n(rst_n),
        .tx_data(tx_data), .tx_start(tx_start), .tx_busy(tx_busy), .txd(txd)
    );

    localparam [7:0] ACK = 8'h06;
    localparam [7:0] NAK = 8'h15;

    typedef enum logic [4:0] {
        S_CMD, S_ADDR0, S_ADDR1, S_ADDR2, S_LEN,
        S_RX_PAYLOAD,
        S_WR_SETTLE, S_WR_ISSUE, S_WR_WAIT,
        S_RD_SETTLE, S_RD_ISSUE, S_RD_WAIT, S_RD_SEND,
        S_TX_WAIT,
        S_ACK_LAUNCH, S_ACK_WAIT,
        S_NAK_LAUNCH, S_NAK_WAIT
    } state_t;

    state_t state;

    logic        is_write;
    logic [23:0] base_addr;
    logic [7:0]  length_bytes;
    logic [7:0]  bytes_left;
    logic [7:0]  rx_count;
    logic [5:0]  chunk_index;
    logic [2:0]  lane;
    logic [6:0]  settle_count;
    logic [63:0] chunk_data;

    // 31 x 64-bit payload buffer (248 bytes max)
    logic [63:0] payload_mem [0:MAX_CHUNKS-1];

    integer k;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_CMD;
            is_write     <= 1'b0;
            base_addr    <= 24'h0;
            length_bytes <= 8'h0;
            bytes_left   <= 8'h0;
            rx_count     <= 8'h0;
            chunk_index  <= 6'd0;
            lane         <= 3'd0;
            settle_count <= 7'd0;
            chunk_data   <= 64'h0;
            mem_addr     <= 28'h0;
            mem_width    <= `RAM_WIDTH64;
            mem_data_in  <= 64'h0;
            mem_wstrobe  <= 1'b0;
            mem_rstrobe  <= 1'b0;
            tx_data      <= 8'h0;
            tx_start     <= 1'b0;
            led_busy     <= 1'b0;
            led_error    <= 1'b0;
            for (k = 0; k < MAX_CHUNKS; k = k + 1)
                payload_mem[k] <= 64'h0;
        end else begin
            mem_wstrobe <= 1'b0;
            mem_rstrobe <= 1'b0;
            tx_start    <= 1'b0;
            led_error   <= 1'b0;

            case (state)
                S_CMD: begin
                    led_busy <= 1'b0;
                    if (rx_valid) begin
                        if (rx_data == 8'h57) begin // 'W'
                            is_write <= 1'b1;
                            led_busy <= 1'b1;
                            state    <= S_ADDR0;
                        end else if (rx_data == 8'h52) begin // 'R'
                            is_write <= 1'b0;
                            led_busy <= 1'b1;
                            state    <= S_ADDR0;
                        end else begin
                            led_error <= 1'b1;
                            state     <= S_NAK_LAUNCH;
                        end
                    end
                end

                S_ADDR0: if (rx_valid) begin base_addr[23:16] <= rx_data; state <= S_ADDR1; end
                S_ADDR1: if (rx_valid) begin base_addr[15:8]  <= rx_data; state <= S_ADDR2; end
                S_ADDR2: if (rx_valid) begin base_addr[7:0]   <= rx_data; state <= S_LEN;   end

                S_LEN: if (rx_valid) begin
                    length_bytes <= rx_data;
                    bytes_left   <= rx_data;
                    rx_count     <= 8'd0;
                    chunk_index  <= 6'd0;
                    lane         <= 3'd0;
                    if (!mem_ready || !mem_calib_done ||
                        rx_data == 8'd0 || rx_data > MAX_BYTES[7:0] ||
                        rx_data[2:0] != 3'b000 || base_addr[2:0] != 3'b000 ||
                        ({1'b0, base_addr} + {17'd0, rx_data}) > 25'h1000000) begin
                        led_error <= 1'b1;
                        state     <= S_NAK_LAUNCH;
                    end else if (is_write) begin
                        state <= S_RX_PAYLOAD;
                    end else begin
                        settle_count <= SETTLE_CYCLES[6:0];
                        state        <= S_RD_SETTLE;
                    end
                end

                // Buffer complete WRITE payload before touching DDR2
                S_RX_PAYLOAD: if (rx_valid) begin
                    payload_mem[chunk_index][lane*8 +: 8] <= rx_data;
                    if (rx_count == (length_bytes - 8'd1)) begin
                        chunk_index  <= 6'd0;
                        lane         <= 3'd0;
                        settle_count <= SETTLE_CYCLES[6:0];
                        state        <= S_WR_SETTLE;
                    end else begin
                        rx_count <= rx_count + 8'd1;
                        if (lane == 3'd7) begin
                            lane        <= 3'd0;
                            chunk_index <= chunk_index + 6'd1;
                        end else begin
                            lane <= lane + 3'd1;
                        end
                    end
                end

                // Present stable byte address & data one full cycle before pulsing wstrobe
                S_WR_SETTLE: begin
                    if (settle_count == 7'd0) begin
                        mem_addr    <= {4'b0000, base_addr} + {19'd0, chunk_index, 3'b000};
                        mem_width   <= `RAM_WIDTH64;
                        mem_data_in <= payload_mem[chunk_index];
                        state       <= S_WR_ISSUE;
                    end else begin
                        settle_count <= settle_count - 7'd1;
                    end
                end

                S_WR_ISSUE: begin
                    mem_wstrobe <= 1'b1;
                    state       <= S_WR_WAIT;
                end

                S_WR_WAIT: if (mem_transaction_complete) begin
                    if (bytes_left == 8'd8) begin
                        state <= S_ACK_LAUNCH;
                    end else begin
                        bytes_left   <= bytes_left - 8'd8;
                        chunk_index  <= chunk_index + 6'd1;
                        settle_count <= SETTLE_CYCLES[6:0];
                        state        <= S_WR_SETTLE;
                    end
                end

                // Present stable byte address one full cycle before pulsing rstrobe
                S_RD_SETTLE: begin
                    if (settle_count == 7'd0) begin
                        mem_addr  <= {4'b0000, base_addr} + {19'd0, chunk_index, 3'b000};
                        mem_width <= `RAM_WIDTH64;
                        state     <= S_RD_ISSUE;
                    end else begin
                        settle_count <= settle_count - 7'd1;
                    end
                end

                S_RD_ISSUE: begin
                    mem_rstrobe <= 1'b1;
                    state       <= S_RD_WAIT;
                end

                S_RD_WAIT: if (mem_transaction_complete) begin
                    chunk_data <= mem_data_out;
                    lane       <= 3'd0;
                    state      <= S_RD_SEND;
                end

                S_RD_SEND: begin
                    tx_data  <= chunk_data[lane*8 +: 8];
                    tx_start <= 1'b1;
                    state    <= S_TX_WAIT;
                end

                S_TX_WAIT: if (!tx_busy && !tx_start) begin
                    if (lane == 3'd7) begin
                        if (bytes_left == 8'd8) begin
                            led_busy <= 1'b0;
                            state    <= S_CMD;
                        end else begin
                            bytes_left   <= bytes_left - 8'd8;
                            chunk_index  <= chunk_index + 6'd1;
                            settle_count <= SETTLE_CYCLES[6:0];
                            state        <= S_RD_SETTLE;
                        end
                    end else begin
                        lane  <= lane + 3'd1;
                        state <= S_RD_SEND;
                    end
                end

                S_ACK_LAUNCH: begin
                    tx_data  <= ACK;
                    tx_start <= 1'b1;
                    state    <= S_ACK_WAIT;
                end
                S_ACK_WAIT: if (!tx_busy && !tx_start) begin
                    led_busy <= 1'b0;
                    state    <= S_CMD;
                end

                S_NAK_LAUNCH: begin
                    tx_data  <= NAK;
                    tx_start <= 1'b1;
                    state    <= S_NAK_WAIT;
                end
                S_NAK_WAIT: if (!tx_busy && !tx_start) begin
                    led_busy <= 1'b0;
                    state    <= S_CMD;
                end

                default: state <= S_CMD;
            endcase
        end
    end
endmodule