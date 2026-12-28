// =====================================================================
// uart_rx.sv
// Simple 8N1 UART receiver. Samples the middle of each bit.
// Drive clk with clk_cpu (66 MHz by default here).
// =====================================================================
module uart_rx #(
    parameter int CLK_FREQ_HZ = 66_000_000,
    parameter int BAUD_RATE   = 115_200
)(
    input  logic       clk,
    input  logic       rst_n,
    input  logic       rxd,          // serial in (= UART_TXD_IN pin)

    output logic [7:0] rx_data,
    output logic       rx_valid      // 1-cycle pulse when a byte is ready
);

    localparam int CYCLES_PER_BIT = (CLK_FREQ_HZ + (BAUD_RATE / 2)) / BAUD_RATE;

    typedef enum logic [1:0] { IDLE, START_CHK, DATA_BITS, STOP_BIT } state_t;
    state_t state;

    logic [$clog2(CYCLES_PER_BIT)-1:0] cycle_cnt;
    logic [2:0]                        bit_idx;
    logic [7:0]                        shift_reg;
    logic                              rxd_sync0, rxd_sync1;   // 2-FF input synchronizer

    always_ff @(posedge clk) begin
        rxd_sync0 <= rxd;
        rxd_sync1 <= rxd_sync0;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= IDLE;
            cycle_cnt <= '0;
            bit_idx   <= '0;
            rx_valid  <= 1'b0;
            rx_data   <= '0;
        end else begin
            rx_valid <= 1'b0;

            unique case (state)
                IDLE: begin
                    cycle_cnt <= '0;
                    if (!rxd_sync1) state <= START_CHK;   // falling edge = start bit
                end

                // wait half a bit period, re-check it's still low (real start bit, not noise)
                START_CHK: begin
                    if (cycle_cnt == (CYCLES_PER_BIT/2)) begin
                        cycle_cnt <= '0;
                        if (!rxd_sync1) begin
                            bit_idx <= '0;
                            state   <= DATA_BITS;
                        end else begin
                            state <= IDLE;   // was glitch, not a real start bit
                        end
                    end else begin
                        cycle_cnt <= cycle_cnt + 1'b1;
                    end
                end

                DATA_BITS: begin
                    if (cycle_cnt == CYCLES_PER_BIT-1) begin
                        cycle_cnt           <= '0;
                        shift_reg[bit_idx]  <= rxd_sync1;   // LSB first
                        if (bit_idx == 3'd7) begin
                            state <= STOP_BIT;
                        end else begin
                            bit_idx <= bit_idx + 1'b1;
                        end
                    end else begin
                        cycle_cnt <= cycle_cnt + 1'b1;
                    end
                end

                STOP_BIT: begin
                    if (cycle_cnt == CYCLES_PER_BIT-1) begin
                        rx_data  <= shift_reg;
                        rx_valid <= 1'b1;
                        state    <= IDLE;
                    end else begin
                        cycle_cnt <= cycle_cnt + 1'b1;
                    end
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
