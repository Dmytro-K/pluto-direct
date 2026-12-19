// SPDX-License-Identifier: MIT
// Detects the 10 MHz reference on the ADF4001 REFIN.
//
// REFIN is only wired to the ADF4001, so the PLL is programmed with MUXOUT = R divider output
// (REFIN / R, R = 1) and MUXOUT is counted here against the 40 MHz VCTCXO clock. The R counter
// runs whether or not the charge pump is three-stated, so the reference can be seen before the
// loop is closed.
//
// A window of 2^WINDOW_LOG2 clk cycles expects EXPECTED edges (10 MHz pulses) or EXPECTED/2 (if
// MUXOUT toggles at REFIN/2R). An absent or chattering input gives no edges or a random count.
// present rises after GOOD_N good windows in a row and falls after BAD_N bad windows in a row.
module adf4001_refdet #(
    parameter int          WINDOW_LOG2 = 16,        // 1.6384 ms at 40 MHz
    parameter logic [15:0] EXPECTED    = 16'd16384, // 10 MHz * 2^16 / 40 MHz
    parameter logic [15:0] TOL         = 16'd64,    // +-0.4 %
    parameter logic [5:0]  GOOD_N      = 6'd32,     // ~52 ms to declare present
    parameter logic [5:0]  BAD_N       = 6'd8       // ~13 ms to declare absent
) (
    input  logic        clk,      // 40 MHz from the VCTCXO
    input  logic        muxout,
    output logic        present,
    output logic [15:0] count     // edges in the last window
);
    logic [15:0] mux_bin = '0;
    logic [15:0] mux_gray = '0;

    always_ff @(posedge muxout) begin
        mux_bin  <= mux_bin + 1'b1;
        mux_gray <= mux_bin ^ (mux_bin >> 1);
    end

    (* ASYNC_REG = "TRUE" *) logic [15:0] gray_s1 = '0;
    (* ASYNC_REG = "TRUE" *) logic [15:0] gray_s2 = '0;

    always_ff @(posedge clk) begin
        gray_s1 <= mux_gray;
        gray_s2 <= gray_s1;
    end

    function automatic logic [15:0] gray_to_bin(logic [15:0] g);
        logic [15:0] b;
        b[15] = g[15];
        for (int i = 14; i >= 0; i--) b[i] = b[i+1] ^ g[i];
        return b;
    endfunction

    logic [WINDOW_LOG2-1:0] tick = '0;
    logic [15:0] last = '0;
    logic [5:0]  good = '0;
    logic [5:0]  bad = '0;
    logic        present_q = 1'b0;
    logic [15:0] count_q = '0;
    logic [15:0] now;
    logic [15:0] delta;
    logic        full;
    logic        half;

    assign present = present_q;
    assign count   = count_q;
    assign now     = gray_to_bin(gray_s2);
    assign delta   = now - last;
    assign full    = (delta >= EXPECTED - TOL) && (delta <= EXPECTED + TOL);
    assign half    = (delta >= (EXPECTED >> 1) - (TOL >> 1)) &&
                     (delta <= (EXPECTED >> 1) + (TOL >> 1));

    always_ff @(posedge clk) begin
        tick <= tick + 1'b1;
        if (&tick) begin
            last    <= now;
            count_q <= delta;
            if (full || half) begin
                bad <= '0;
                if (good == GOOD_N) present_q <= 1'b1;
                else good <= good + 1'b1;
            end else begin
                good <= '0;
                if (bad == BAD_N) present_q <= 1'b0;
                else bad <= bad + 1'b1;
            end
        end
    end
endmodule
