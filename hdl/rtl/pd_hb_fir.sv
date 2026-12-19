// SPDX-License-Identifier: BSD-2-Clause
// Folded symmetric FIR with the side taps of the half-band low-pass: the part that the
// decimator and the interpolator have in common.
//
//   out_data = round((sum(hb_coef(i) * (x[11-i] + x[12+i]), i = 0..11) + in_centre * 2^17)
//                    / 2^SHIFT)
//
// x[0] is the sample accepted together with in_centre. Every multiplier serves FOLD pairs, one
// per clock, so a new sample may come once per FOLD enabled clocks (ready). One DSP48E1 per
// multiplier and rail: pre-adder, multiplier and accumulator; the centre tap enters through
// the C port.
//
// The filter has 47 taps: the centre tap is 0.5, the other even taps are 0, and the symmetric
// pairs are h(+-(2i + 1)) = hb_coef(i) / 2^18. Minimax design: a linear program over 0..0.2 of
// the higher rate with the DC gain fixed to 1, then rounded. The sum of the pairs is exactly
// 2^16, so the DC gain stays exactly 1. Computed response of the integer coefficients: ripple
// 0.0017 dB up to 0.4 of the lower rate, stopband -80.0 dB from 0.6 of the lower rate.
module pd_hb_fir #(
    parameter int RAILS = 4,
    parameter int W = 18,
    parameter int FOLD = 2,
    parameter int SHIFT = 18
) (
    input  logic                    clk,
    input  logic                    rst,
    input  logic                    ce,
    output logic                    ready,
    input  logic                    in_valid,
    input  logic [RAILS-1:0][W-1:0] in_data,
    input  logic [RAILS-1:0][W-1:0] in_centre,
    output logic                    out_valid,
    output logic [RAILS-1:0][W-1:0] out_data
);
    localparam int HB_PAIRS = 12;
    localparam int HB_COEF_W = 18;
    localparam int HB_FRAC = 18;

    // Zero past the last pair: a folded multiplier may have idle slots
    function automatic logic signed [HB_COEF_W-1:0] hb_coef(input int i);
        case (i)
            0: return 18'sd82957;
            1: return -18'sd26383;
            2: return 18'sd14400;
            3: return -18'sd8902;
            4: return 18'sd5688;
            5: return -18'sd3608;
            6: return 18'sd2224;
            7: return -18'sd1303;
            8: return 18'sd713;
            9: return -18'sd351;
            10: return 18'sd151;
            11: return -18'sd50;
            default: return 18'sd0;
        endcase
    endfunction

    localparam int MULTS = (HB_PAIRS + FOLD - 1) / FOLD;
    localparam int TAPS = 2 * HB_PAIRS;
    localparam int AW = $clog2(TAPS);
    localparam int SW = $clog2(FOLD);
    localparam int SUM_W = W + HB_COEF_W + 2;
    localparam logic signed [SUM_W-1:0] ROUND = SUM_W'(1) <<< (SHIFT - 1);

    // The history is in distributed RAM, one copy per read port. hist_valid makes everything
    // older than the reset read as zero, so that a restart never replays samples of the
    // previous run.
    logic [AW-1:0]   newest, w_addr;
    logic [TAPS-1:0] hist_valid;
    logic            w_en;

    assign w_addr = newest + AW'(1);
    assign w_en   = ce && in_valid;

    logic          busy;
    logic [SW-1:0] slot;

    assign ready = !busy || slot == SW'(FOLD - 1);

    always_ff @(posedge clk) begin
        if (rst) begin
            newest     <= '0;
            hist_valid <= '0;
            busy       <= 1'b0;
            slot       <= '0;
        end else if (ce) begin
            if (in_valid) begin
                newest     <= w_addr;
                hist_valid <= {hist_valid[TAPS-2:0], 1'b1};
                busy       <= 1'b1;
                slot       <= '0;
            end else if (ready) begin
                busy <= 1'b0;
            end else begin
                slot <= slot + SW'(1);
            end
        end
    end

    // [0] operands, [1] pre-adder, [2] product, [3] accumulator, [4] total
    logic [2:0] first;
    logic [4:0] last;

    always_ff @(posedge clk) begin
        if (rst) begin
            first <= '0;
            last  <= '0;
        end else if (ce) begin
            first <= {first[1:0], busy && slot == '0};
            last  <= {last[3:0], busy && slot == SW'(FOLD - 1)};
        end
    end

    logic [RAILS-1:0][W-1:0] centre_0, centre_1, centre_2;

    always_ff @(posedge clk) begin
        if (ce) begin
            centre_0 <= in_centre;
            centre_1 <= centre_0;
            centre_2 <= centre_1;
        end
    end

    logic signed [SUM_W-1:0] acc [RAILS][MULTS];

    for (genvar m = 0; m < MULTS; m++) begin : gen_mult
        (* ram_style = "distributed" *) logic [RAILS*W-1:0] hist_new [2**AW];
        (* ram_style = "distributed" *) logic [RAILS*W-1:0] hist_old [2**AW];
        logic [AW-1:0]               addr_new, addr_old;
        logic [RAILS-1:0][W-1:0]     rd_new, rd_old;
        logic                        new_valid, old_valid;
        logic signed [HB_COEF_W-1:0] coef, coef_b1, coef_b2;

        always_comb begin
            int pair;
            pair      = m * FOLD + int'(slot);
            coef      = hb_coef(pair);
            addr_new  = newest - AW'(HB_PAIRS - 1 - pair);
            addr_old  = newest - AW'(HB_PAIRS + pair);
            new_valid = 1'b0;
            old_valid = 1'b0;
            if (pair < HB_PAIRS) begin
                new_valid = hist_valid[HB_PAIRS-1-pair];
                old_valid = hist_valid[HB_PAIRS+pair];
            end
        end

        always_ff @(posedge clk) begin
            if (w_en) begin
                hist_new[w_addr] <= in_data;
                hist_old[w_addr] <= in_data;
            end
        end

        assign rd_new = hist_new[addr_new];
        assign rd_old = hist_old[addr_old];

        always_ff @(posedge clk) begin
            if (ce) begin
                coef_b1 <= coef;
                coef_b2 <= coef_b1;
            end
        end

        for (genvar r = 0; r < RAILS; r++) begin : gen_rail
            logic signed [W-1:0]         a, d;
            logic signed [W:0]           ad;
            logic signed [W+HB_COEF_W:0] prod;
            logic signed [SUM_W-1:0]     c, p;

            always_ff @(posedge clk) begin
                if (ce) begin
                    a    <= new_valid ? signed'(rd_new[r]) : '0;
                    d    <= old_valid ? signed'(rd_old[r]) : '0;
                    ad   <= (W + 1)'(a) + (W + 1)'(d);
                    prod <= ad * coef_b2;
                    p    <= (first[2] ? c : p) + SUM_W'(prod);
                end
            end

            // The centre tap and the rounding constant enter once per output
            if (m == 0) begin : gen_c
                always_ff @(posedge clk) begin
                    if (ce) begin
                        c <= (SUM_W'(signed'(centre_2[r])) <<< (HB_FRAC - 1)) + ROUND;
                    end
                end
            end else begin : gen_no_c
                assign c = '0;
            end

            assign acc[r][m] = p;
        end
    end

    for (genvar r = 0; r < RAILS; r++) begin : gen_out
        // Plain carry chains are fast enough; left alone, Vivado puts them in DSP blocks
        (* use_dsp = "no" *) logic signed [SUM_W-1:0] total_next, total;
        logic signed [SUM_W-1:0] scaled;
        logic                    fits;

        always_comb begin
            total_next = '0;
            for (int m = 0; m < MULTS; m++) begin
                total_next += acc[r][m];
            end
        end

        assign scaled = total >>> SHIFT;
        assign fits   = scaled[SUM_W-1:W-1] == '0 || scaled[SUM_W-1:W-1] == '1;

        always_ff @(posedge clk) begin
            if (ce) begin
                total       <= total_next;
                out_data[r] <= fits ? scaled[W-1:0] :
                               {scaled[SUM_W-1], {(W - 1){~scaled[SUM_W-1]}}};
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
        end else if (ce) begin
            out_valid <= last[4];
        end
    end
endmodule
