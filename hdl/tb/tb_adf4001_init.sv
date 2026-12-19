// SPDX-License-Identifier: BSD-2-Clause
// adf4001_init against a model of the serial port of the ADF4001: words, their order, the pin
// timing, and changes of the reference selection at any moment.
module tb_adf4001_init;
    timeunit 1ns;
    timeprecision 1ps;

    localparam int WAIT_CYCLES = 50;

    logic clk = 1'b0;
    logic ext_ref_en = 1'b0;
    logic le, sclk, mosi, cp_active;

    always #100 clk = !clk;  // 5 MHz, in ns

    adf4001_init #(.WAIT_CYCLES(WAIT_CYCLES)) dut (
        .clk       (clk),
        .ext_ref_en(ext_ref_en),
        .spi_le    (le),
        .spi_sclk  (sclk),
        .spi_mosi  (mosi),
        .cp_active (cp_active)
    );

    // The model: 24 bits, sampled with the rising clock, loaded with the rising LE
    logic [23:0] sr;
    int          bits = 0;
    int          words = 0;
    int          rounds = 0;
    logic        round_cp;       // charge pump on, as this round says
    logic        chip_cp = 1'b0; // as the function latch of the chip says
    realtime     mosi_at = 0;
    realtime     sclk_at = 0;

    always @(mosi) begin
        mosi_at = $realtime;
        if (bits != 0 && sclk) $fatal(1, "MOSI changed while SCLK is high");
    end
    always @(posedge sclk) begin
        if (le) $fatal(1, "clock while LE is high");
        if ($realtime - mosi_at < 10) $fatal(1, "setup time");
        sclk_at = $realtime;
        sr      = {sr[22:0], mosi};
        bits++;
    end

    always @(posedge le) begin
        if (bits != 24) $fatal(1, "%0d bits in a word", bits);
        if (sclk || $realtime - sclk_at < 10) $fatal(1, "LE too early");
        bits = 0;
        case (words % 4)
            0: begin
                round_cp = !sr[8];
                // Maximum current, positive polarity, MUXOUT = R divider output
                if ((sr | 24'h100) != 24'h1F81C3) $fatal(1, "initialization latch %h", sr);
            end
            1: begin
                if (sr != (round_cp ? 24'h1F80C2 : 24'h1F81C2)) $fatal(1, "function latch %h", sr);
                chip_cp = !sr[8];
            end
            2: if (sr != 24'h000004) $fatal(1, "R latch %h", sr);
            default: begin
                if (sr != 24'h000401) $fatal(1, "N latch %h", sr);
                rounds++;
            end
        endcase
        words++;
    end

    // cp_active may lag behind the chip during a round, but not after it
    task automatic settle(input logic expected);
        int quiet;
        quiet = 0;
        while (quiet < 4 * WAIT_CYCLES) begin
            @(posedge clk);
            quiet = (le && words % 4 == 0) ? quiet + 1 : 0;
        end
        if (cp_active != expected || chip_cp != expected)
            $fatal(1, "selection %0b: cp_active %0b, chip %0b", expected, cp_active, chip_cp);
    endtask

    initial begin
        settle(1'b0);
        if (rounds != 1) $fatal(1, "%0d rounds after power-up", rounds);
        for (int i = 0; i < 200; i++) begin
            // A few changes, close together or far apart; the last one counts
            repeat ($urandom_range(1, 4)) begin
                ext_ref_en = !ext_ref_en;
                #($urandom_range(1, 100000));
            end
            settle(ext_ref_en);
        end
        if (rounds < 50) $fatal(1, "only %0d rounds", rounds);
        $display("PASS tb_adf4001_init: %0d rounds", rounds);
        $finish;
    end

    initial begin
        #200ms;
        $fatal(1, "timeout");
    end
endmodule
