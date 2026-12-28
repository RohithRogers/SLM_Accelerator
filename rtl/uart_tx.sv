// =====================================================================
// uart_tx.sv
// Simple 8N1 UART transmitter.
// Drive clk with clk_cpu (66 MHz by default here).
// =====================================================================
module uart_tx #(
    parameter int CLK_FREQ_HZ = 66_000_000,
    parameter int BAUD_RATE   = 115_200
)(
    input  logic       clk,
    input  logic       rst_n,

    input  logic [7:0] tx_data,
    input  logic       tx_start,     // 1-cycle pulse to begin sending tx_data
    output logic       tx_busy,      // high while a byte is being sent

    output logic       txd           // serial out (= UART_RXD_OUT pin)
);

    localparam int CYCLES_PER_BIT = (CLK_FREQ_HZ + (BAUD_RATE / 2)) / BAUD_RATE;
    typedef enum logic [1:0] { IDLE, START_BIT, DATA_BITS, STOP_BIT } state_t;
    state_t state;

    logic [$clog2(CYCLES_PER_BIT)-1:0] cycle_cnt;
    logic [2:0]                        bit_idx;
    logic [7:0]                        shift_reg;

    assign tx_busy = (state != IDLE);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= IDLE;
            cycle_cnt <= '0;
            bit_idx   <= '0;
            txd       <= 1'b1;   // idle line is high
        end else begin
            unique case (state)
                IDLE: begin
                    txd <= 1'b1;
                    if (tx_start) begin
                        shift_reg <= tx_data;
                        cycle_cnt <= '0;
                        state     <= START_BIT;
                    end
                end

                START_BIT: begin
                    txd <= 1'b0;
                    if (cycle_cnt == CYCLES_PER_BIT-1) begin
                        cycle_cnt <= '0;
                        bit_idx   <= '0;
                        state     <= DATA_BITS;
                    end else begin
                        cycle_cnt <= cycle_cnt + 1'b1;
                    end
                end

                DATA_BITS: begin
                    txd <= shift_reg[bit_idx];
                    if (cycle_cnt == CYCLES_PER_BIT-1) begin
                        cycle_cnt <= '0;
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
                    txd <= 1'b1;
                    if (cycle_cnt == CYCLES_PER_BIT-1) begin
                        state <= IDLE;
                    end else begin
                        cycle_cnt <= cycle_cnt + 1'b1;
                    end
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
