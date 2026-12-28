`timescale 1ns/1ps
`include "io_def.vh"

module tb_uart_ddr2_bridge;

    localparam integer CLK_FREQ_HZ = 66_000_000;
    localparam integer BAUD_RATE   = 3_300_000;
    localparam integer BIT_CYCLES  = (CLK_FREQ_HZ + (BAUD_RATE / 2)) / BAUD_RATE;

    localparam [7:0] ACK = 8'h06;
    localparam [7:0] NAK = 8'h15;

    reg         clk_cpu;
    reg         clk_mem;
    reg         rst_n;
    reg         rxd;
    wire        txd;

    wire [27:0] mem_addr;
    wire [1:0]  mem_width;
    wire [63:0] mem_data_in, mem_data_out;
    wire        mem_wstrobe, mem_rstrobe;
    wire        mem_transaction_complete, mem_ready, mem_calib_done;
    wire        led_busy, led_error;

    wire [15:0] ddr2_dq;
    wire [1:0]  ddr2_dqs_n, ddr2_dqs_p, ddr2_dm;
    wire [12:0] ddr2_addr;
    wire [2:0]  ddr2_ba;
    wire        ddr2_ras_n, ddr2_cas_n, ddr2_we_n;
    wire [0:0]  ddr2_ck_p, ddr2_ck_n, ddr2_cke, ddr2_cs_n, ddr2_odt;

    initial begin
        clk_cpu = 1'b0;
        clk_mem = 1'b0;
    end
    always #7.576 clk_cpu = ~clk_cpu; // 66 MHz
    always #2.500 clk_mem = ~clk_mem; // 200 MHz

    mem_example u_mem (
        .clk_mem              (clk_mem),
        .rst_n                (rst_n),
        .ddr2_dq              (ddr2_dq),
        .ddr2_dqs_n           (ddr2_dqs_n),
        .ddr2_dqs_p           (ddr2_dqs_p),
        .ddr2_addr            (ddr2_addr),
        .ddr2_ba              (ddr2_ba),
        .ddr2_ras_n           (ddr2_ras_n),
        .ddr2_cas_n           (ddr2_cas_n),
        .ddr2_we_n            (ddr2_we_n),
        .ddr2_ck_p            (ddr2_ck_p),
        .ddr2_ck_n            (ddr2_ck_n),
        .ddr2_cke             (ddr2_cke),
        .ddr2_cs_n            (ddr2_cs_n),
        .ddr2_dm              (ddr2_dm),
        .ddr2_odt             (ddr2_odt),
        .cpu_clk              (clk_cpu),
        .addr                 (mem_addr),
        .width                (mem_width),
        .data_in              (mem_data_in),
        .data_out             (mem_data_out),
        .rstrobe              (mem_rstrobe),
        .wstrobe              (mem_wstrobe),
        .transaction_complete (mem_transaction_complete),
        .ready                (mem_ready),
        .calib_done           (mem_calib_done)
    );

    uart_ddr2_bridge #(
        .CLK_FREQ_HZ   (CLK_FREQ_HZ),
        .BAUD_RATE     (BAUD_RATE),
        .MAX_BYTES     (248),
        .SETTLE_CYCLES (8)
    ) u_dut (
        .clk                      (clk_cpu),
        .rst_n                    (rst_n),
        .rxd                      (rxd),
        .txd                      (txd),
        .mem_addr                 (mem_addr),
        .mem_width                (mem_width),
        .mem_data_in              (mem_data_in),
        .mem_data_out             (mem_data_out),
        .mem_wstrobe              (mem_wstrobe),
        .mem_rstrobe              (mem_rstrobe),
        .mem_transaction_complete (mem_transaction_complete),
        .mem_ready                (mem_ready),
        .mem_calib_done           (mem_calib_done),
        .led_busy                 (led_busy),
        .led_error                (led_error)
    );

    // ---------------------------------------------------------
    // Full-duplex background UART RX monitor & FIFO
    // (Captures DUT TX bytes even if they arrive during TB TX stop bit)
    // ---------------------------------------------------------
    reg [7:0] rx_fifo [0:511];
    reg [9:0] rx_wr_ptr;
    reg [9:0] rx_rd_ptr;
    reg [7:0] rx_shift;
    integer   rx_bit;

    initial begin
        rx_wr_ptr = 10'd0;
        rx_rd_ptr = 10'd0;
    end

    always begin
        wait (rst_n === 1'b1 && txd === 1'b1);
        @(negedge txd);
        if (rst_n === 1'b1) begin
            repeat (BIT_CYCLES / 2) @(posedge clk_cpu);
            if (txd !== 1'b0) begin
                $display("FATAL [%0t]: Invalid UART start bit!", $time);
                $finish;
            end
            for (rx_bit = 0; rx_bit < 8; rx_bit = rx_bit + 1) begin
                repeat (BIT_CYCLES) @(posedge clk_cpu);
                rx_shift[rx_bit] = txd;
            end
            repeat (BIT_CYCLES) @(posedge clk_cpu);
            if (txd !== 1'b1) begin
                $display("FATAL [%0t]: Invalid UART stop bit!", $time);
                $finish;
            end
            rx_fifo[rx_wr_ptr[8:0]] = rx_shift;
            rx_wr_ptr = rx_wr_ptr + 10'd1;
        end
    end

    // Module-level buffers for Verilog-2001 compatibility
    reg [7:0] expected_buf [0:247];
    reg [7:0] actual_buf   [0:247];
    reg [7:0] b_check      [0:7];
    reg [7:0] test_lengths [0:6];

    integer total_pass;
    integer total_fail;

    // ---------------------------------------------------------
    // UART BFM tasks (8N1, LSB first)
    // ---------------------------------------------------------
    task uart_send_byte;
        input [7:0] data;
        integer i;
        begin
            rxd = 1'b0;
            repeat (BIT_CYCLES) @(posedge clk_cpu);
            for (i = 0; i < 8; i = i + 1) begin
                rxd = data[i];
                repeat (BIT_CYCLES) @(posedge clk_cpu);
            end
            rxd = 1'b1;
            repeat (BIT_CYCLES) @(posedge clk_cpu);
        end
    endtask

    task uart_recv_byte;
        output [7:0] data;
        begin
            wait (rx_rd_ptr != rx_wr_ptr);
            data      = rx_fifo[rx_rd_ptr[8:0]];
            rx_rd_ptr = rx_rd_ptr + 10'd1;
        end
    endtask

    // Helper to print a byte buffer in hex (16 bytes per line)
    task print_expected_buf;
        input [7:0] len;
        integer i;
        begin
            $write("  SENT (%3d B):", len);
            for (i = 0; i < len; i = i + 1) begin
                if (i != 0 && (i % 16) == 0)
                    $write("\n                ");
                $write(" %02h", expected_buf[i]);
            end
            $write("\n");
        end
    endtask

    task print_actual_buf;
        input [7:0] len;
        integer i;
        begin
            $write("  RECV (%3d B):", len);
            for (i = 0; i < len; i = i + 1) begin
                if (i != 0 && (i % 16) == 0)
                    $write("\n                ");
                $write(" %02h", actual_buf[i]);
            end
            $write("\n");
        end
    endtask

    // ---------------------------------------------------------
    // High-level WRITE / READ test helper (matches pc_ddr2_test.py)
    // ---------------------------------------------------------
    task run_write_read_test;
        input integer    test_no;
        input [23:0]     base_addr;
        input [7:0]      length_bytes;
        reg   [7:0]      resp;
        integer          i, mismatches;
        begin
            for (i = 0; i < length_bytes; i = i + 1)
                expected_buf[i] = ((i + test_no * 37) ^ 8'hA5) & 8'hFF;

            $display("\n--- TEST %0d: addr=0x%06h, len=%0d bytes ---", test_no, base_addr, length_bytes);
            print_expected_buf(length_bytes);

            // Send WRITE packet
            uart_send_byte(8'h57); // 'W'
            uart_send_byte(base_addr[23:16]);
            uart_send_byte(base_addr[15:8]);
            uart_send_byte(base_addr[7:0]);
            uart_send_byte(length_bytes);
            for (i = 0; i < length_bytes; i = i + 1)
                uart_send_byte(expected_buf[i]);

            uart_recv_byte(resp);
            $display("  WRITE RESP   : 0x%02h", resp);
            if (resp !== ACK) begin
                $display("FAIL [TEST %0d]: Expected ACK (0x06), got 0x%02h", test_no, resp);
                total_fail = total_fail + 1;
            end else begin
                // Send READ packet
                uart_send_byte(8'h52); // 'R'
                uart_send_byte(base_addr[23:16]);
                uart_send_byte(base_addr[15:8]);
                uart_send_byte(base_addr[7:0]);
                uart_send_byte(length_bytes);

                for (i = 0; i < length_bytes; i = i + 1)
                    uart_recv_byte(actual_buf[i]);

                print_actual_buf(length_bytes);

                mismatches = 0;
                for (i = 0; i < length_bytes; i = i + 1) begin
                    if (actual_buf[i] !== expected_buf[i]) begin
                        if (mismatches == 0)
                            $display("FAIL [TEST %0d @ 0x%06h, len=%0d]: First mismatch at offset %0d: exp=0x%02h got=0x%02h",
                                     test_no, base_addr, length_bytes, i, expected_buf[i], actual_buf[i]);
                        mismatches = mismatches + 1;
                    end
                end

                if (mismatches == 0) begin
                    $display("PASS [TEST %0d @ 0x%06h, len=%0d bytes]", test_no, base_addr, length_bytes);
                    total_pass = total_pass + 1;
                end else begin
                    total_fail = total_fail + 1;
                end
            end
        end
    endtask

    // ---------------------------------------------------------
    // Main test sequence
    // ---------------------------------------------------------
    integer t, mask_err;
    reg [7:0] resp;
    reg [7:0] exp_byte;

    initial begin
        total_pass      = 0;
        total_fail      = 0;
        test_lengths[0] = 8'd8;
        test_lengths[1] = 8'd16;
        test_lengths[2] = 8'd24;
        test_lengths[3] = 8'd32;
        test_lengths[4] = 8'd64;
        test_lengths[5] = 8'd128;
        test_lengths[6] = 8'd248;

        rst_n = 1'b0;
        rxd   = 1'b1;
        repeat (20) @(posedge clk_cpu);
        rst_n = 1'b1;

        wait (mem_ready && mem_calib_done);
        repeat (10) @(posedge clk_cpu);
        $display("=== DDR2 Calibrated & Ready at %0t ===", $time);

        // 1. Exact pc_ddr2_test.py sweep
        for (t = 0; t < 7; t = t + 1) begin
            run_write_read_test(t + 1, 24'h000020 + (t * 24'h000100), test_lengths[t]);
        end

        // 2. Odd 8-byte aligned start (tests starting on Beat 1 / upper half of BL8 burst)
        run_write_read_test(8, 24'h000808, 8'd24);
        run_write_read_test(9, 24'h000908, 8'd64);

        // 3. Mask-preservation check: write 0x0A00 (lower 8B), write 0x0A08 (upper 8B), re-read 0x0A00
        run_write_read_test(10, 24'h000A00, 8'd8);
        run_write_read_test(11, 24'h000A08, 8'd8);

        $display("\n--- MASK PRESERVATION RE-READ @ 0x000a00 (len=8 bytes) ---");
        uart_send_byte(8'h52);
        uart_send_byte(8'h00); uart_send_byte(8'h0A); uart_send_byte(8'h00);
        uart_send_byte(8'd8);
        for (t = 0; t < 8; t = t + 1)
            uart_recv_byte(b_check[t]);

        $write("  EXP  (  8 B):");
        for (t = 0; t < 8; t = t + 1) begin
            exp_byte = ((t + 10 * 37) ^ 8'hA5) & 8'hFF;
            $write(" %02h", exp_byte);
        end
        $write("\n  RECV (  8 B):");
        for (t = 0; t < 8; t = t + 1)
            $write(" %02h", b_check[t]);
        $write("\n");

        mask_err = 0;
        for (t = 0; t < 8; t = t + 1) begin
            if (b_check[t] !== (((t + 10 * 37) ^ 8'hA5) & 8'hFF)) begin
                $display("FAIL [MASK PRESERVATION]: Lower 8 bytes at 0x000A00 clobbered at byte %0d!", t);
                mask_err = 1;
            end
        end
        if (mask_err) begin
            total_fail = total_fail + 1;
        end else begin
            $display("PASS [MASK PRESERVATION]: Writing upper half 0x000A08 preserved lower half 0x000A00");
            total_pass = total_pass + 1;
        end

        // 4. Error handling check: misaligned address must return NAK (0x15)
        $display("\n--- NAK CHECK: READ @ misaligned addr 0x000004 (len=8 bytes) ---");
        $display("  SENT CMD     : 52 00 00 04 08");
        uart_send_byte(8'h52);
        uart_send_byte(8'h00); uart_send_byte(8'h00); uart_send_byte(8'h04);
        uart_send_byte(8'd8);
        uart_recv_byte(resp);
        $display("  RECV RESP    : 0x%02h", resp);
        if (resp === NAK) begin
            $display("PASS [NAK CHECK]: Misaligned address properly returned NAK (0x15)");
            total_pass = total_pass + 1;
        end else begin
            $display("FAIL [NAK CHECK]: Expected 0x15, got 0x%02h", resp);
            total_fail = total_fail + 1;
        end

        $display("\n========================================");
        $display("SIMULATION SUMMARY: %0d PASSED, %0d FAILED", total_pass, total_fail);
        $display("========================================");
        $finish;
    end
endmodule