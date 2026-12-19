// SPDX-License-Identifier: BSD-2-Clause
// Loads the latches of the ADF4001 over its three wire port: at power-up, and again whenever the
// reference selection changes. The loop compares the 40 MHz VCTCXO divided by 4 with the 10 MHz
// on REFIN.
module adf4001_init #(
    parameter int WAIT_CYCLES = 10000  // before every word; 2 ms at 5 MHz
) (
    input  logic clk,          // twice the serial clock
    // 1: charge pump active, VCTCXO locked to the 10 MHz on REFIN
    // 0: charge pump three-state, VCTCXO free-running at its mid-rail tune
    input  logic ext_ref_en,
    output logic spi_le,
    output logic spi_sclk,
    output logic spi_mosi,
    output logic cp_active     // charge pump state the ADF4001 has been given
);
    localparam int BITS   = 24;
    localparam int WAIT_W = $clog2(WAIT_CYCLES + 1);

    // The two lowest bits of a word select the latch
    typedef enum logic [1:0] {
        LATCH_R    = 2'b00,
        LATCH_N    = 2'b01,
        LATCH_FUNC = 2'b10,
        LATCH_INIT = 2'b11
    } latch_t;

    function automatic logic [BITS-1:0] func_word(latch_t latch, logic ext_ref);
        return {
            3'b000,    // reserved, no power-down
            3'd7,      // charge pump current setting 2: maximum
            3'd7,      // charge pump current setting 1: maximum
            4'd0,      // fast lock timer
            2'b00,     // fast lock off
            !ext_ref,  // charge pump three-state
            1'b1,      // positive phase detector polarity
            3'b100,    // MUXOUT = R divider output, counted by adf4001_refdet
            2'b00,     // no power-down, counters run
            latch
        };
    endfunction

    // The initialization latch has to be the first word after power-up
    function automatic logic [BITS-1:0] word(logic [1:0] n, logic ext_ref);
        case (n)
            2'd0:    return func_word(LATCH_INIT, ext_ref);
            2'd1:    return func_word(LATCH_FUNC, ext_ref);
            2'd2:    return {8'd0, 14'd1, LATCH_R};
            default: return {3'd0, 13'd4, 6'd0, LATCH_N};
        endcase
    endfunction

    (* ASYNC_REG = "TRUE" *) logic [1:0] ext_ref_sync = '0;
    always_ff @(posedge clk) ext_ref_sync <= {ext_ref_sync[0], ext_ref_en};

    // There is no reset: the FPGA configuration loads these values
    logic              busy = 1'b1;
    logic              ext_ref = 1'b0;  // the selection this round of words is made for
    logic [1:0]        n = '0;
    logic [WAIT_W-1:0] wait_cnt = '0;
    logic              shifting = 1'b0;
    logic [4:0]        bits_left = '0;
    logic [BITS-1:0]   shreg = '0;
    logic              sclk = 1'b0;
    logic              le = 1'b0;
    logic              cp_active_q = 1'b0;

    assign spi_le    = le;
    assign spi_sclk  = sclk;
    assign spi_mosi  = shreg[BITS-1];
    assign cp_active = cp_active_q;

    always_ff @(posedge clk) begin
        if (shifting) begin
            // MOSI changes with the falling edge, the ADF4001 samples on the rising one
            sclk <= !sclk && bits_left != 0;
            if (sclk) begin
                shreg     <= shreg << 1;
                bits_left <= bits_left - 1'b1;
            end else if (bits_left == 0) begin
                le       <= 1'b1;  // the rising edge loads the latch
                shifting <= 1'b0;
                n        <= n + 1'b1;
                if (n == 2'd3) begin
                    busy        <= 1'b0;
                    cp_active_q <= ext_ref;
                end
            end
        end else if (busy) begin
            wait_cnt <= wait_cnt + 1'b1;
            if (wait_cnt == WAIT_W'(WAIT_CYCLES)) begin
                wait_cnt  <= '0;
                le        <= 1'b0;
                shifting  <= 1'b1;
                bits_left <= 5'(BITS);
                // All words of a round must agree, so the selection is sampled only once
                if (n == '0) ext_ref <= ext_ref_sync[1];
                shreg     <= word(n, n == '0 ? ext_ref_sync[1] : ext_ref);
            end
        end else if (ext_ref_sync[1] != ext_ref) begin
            busy <= 1'b1;
        end
    end
endmodule
