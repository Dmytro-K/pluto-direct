// SPDX-License-Identifier: BSD-2-Clause
// ADLNS encoder of one rail (I or Q of a channel): samples in, codes out, both paced by ce.
//
// The scale of a block, and whether it is coded with prediction, follow from the largest error
// and the largest sample of the block, so the samples wait in a delay line until these are known.
// The choice uses the input samples alone: the reconstructed ones depend on the scale. The error
// may then exceed the largest level by a rounding error; the quantizer limits it.
//
// The loop (prediction, error, code, reconstruction) has to close in one clock: at the full rate
// there is a sample in every one.
module pd_adlns_rail_enc (
    input  logic               clk,
    input  logic               ce,
    input  logic               six,       // ADLNS6-B32, otherwise ADLNS8-B32
    input  logic               in_first,  // sample 0 of a block
    input  logic               in_restart,// with in_first: the prediction starts from zero
    input  logic signed [11:0] in_data,
    output logic [7:0]         code,      // {sign, number}; ADLNS6: 6 bits. ENC_LATENCY ce later
    output logic [3:0]         scale,     // of the block of this code
    output logic               plain      // no prediction in this block
);
    import pd_adlns_pkg::*;

    localparam int SCALES = 8;  // 12-bit samples need no more than scale 7

    // ---------------------------------------------------------------- choice

    logic signed [11:0] s0;
    logic               s0_first, s0_restart;
    logic signed [11:0] last_in;
    logic signed [13:0] s1_diff;
    logic signed [11:0] s1_x;
    logic               s1_first;
    logic [12:0]        s2_diff, s2_x;
    logic               s2_first;
    logic [12:0]        max_diff, max_x;    // of the block so far
    logic [12:0]        blk_max;
    logic               blk_plain;
    logic               s3_first;
    logic [3:0]         new_scale;
    logic [3:0]         next_scale;
    logic               next_plain;

    function automatic logic signed [12:0] predict12(input logic signed [11:0] y);
        predict12 = 13'(predict(16'(y)));
    endfunction

    always_comb begin
        new_scale = '0;
        for (int s = 0; s < SCALES - 1; s++) begin
            if (int'(blk_max) > (six ? reach(1'b1, s) : reach(1'b0, s))) new_scale = 4'(s + 1);
        end
    end

    always_ff @(posedge clk) begin
        if (ce) begin
            s0         <= in_data;
            s0_first   <= in_first;
            s0_restart <= in_restart;
            last_in    <= s0;

            s1_x     <= s0;
            s1_diff  <= 14'(s0) - (s0_first && s0_restart ? 14'sd0 : 14'(predict12(last_in)));
            s1_first <= s0_first;

            s2_x     <= 13'(s1_x < 0 ? -13'(s1_x) : 13'(s1_x));
            s2_diff  <= 13'(s1_diff < 0 ? -s1_diff : s1_diff);
            s2_first <= s1_first;

            max_x    <= s2_first || s2_x > max_x ? s2_x : max_x;
            max_diff <= s2_first || s2_diff > max_diff ? s2_diff : max_diff;

            // s2_first: the maxima are those of the whole previous block
            s3_first <= s2_first;
            if (s2_first) begin
                blk_plain <= max_x <= max_diff;
                blk_max   <= max_x <= max_diff ? max_x : max_diff;
            end
            if (s3_first) begin
                next_scale <= new_scale;
                next_plain <= blk_plain;
            end
        end
    end

    // ---------------------------------------------------------------- delay line

    typedef struct packed {
        logic               first;
        logic               restart;
        logic signed [11:0] x;
    } sample_t;

    (* shreg_extract = "yes" *) sample_t line[ENC_DELAY];
    sample_t d;
    assign d = line[ENC_DELAY-1];

    always_ff @(posedge clk) begin
        if (ce) begin
            line[0] <= '{first: in_first, restart: in_restart, x: in_data};
            for (int i = 1; i < ENC_DELAY; i++) line[i] <= line[i-1];
        end
    end

    // ---------------------------------------------------------------- loop

    logic signed [11:0] x;
    logic [2:0]         cur_scale;
    logic               cur_plain;
    logic signed [13:0] p;

    logic signed [14:0] err, err_neg;
    logic               neg;
    logic [13:0]        mag;
    logic [23:0]        scaled;
    step_t              st;
    logic               up;
    logic [1:0][13:0]   p_next;  // for both levels the error can take
    logic               plain_next;

    // The prediction from p plus or minus a level. Every sum takes its rounding bit as the carry
    // in, so there are two carry chains and not five.
    function automatic logic [13:0] follow(input logic signed [13:0] from, input logic minus,
                                           input level_t lvl, input logic [2:0] shift);
        logic [24:0]        shifted;
        logic [15:0]        term;
        logic signed [16:0] sum, next;  // with the carry in as bit 0
        logic signed [15:0] y;
        logic               unused_bits;
        shifted = 25'(lvl) << shift;
        term    = {1'b0, shifted[24:10]};
        sum     = {16'(from), 1'b1} + {minus ? ~term : term, minus ^ shifted[9]};
        y       = sum[16:1];
        next    = {y, 1'b1} + {~(y >>> 4), !y[3]};  // predict(y)
        follow  = next[14:1];
        unused_bits = &{1'b0, shifted[8:0], sum[0], next[16:15], next[0]};
    endfunction

    always_comb begin
        err     = 15'(x) - 15'(p);
        err_neg = 15'(p) - 15'(x);
        neg     = err[14];
        mag     = 14'(neg ? err_neg : err);
        scaled  = {mag, 10'd0} >> cur_scale;
        // An error above the table can only be a rounding error above the largest level
        st      = six ? step_t'(STEPS6[scaled[23:16] != 0 ? 8'd63 : {2'b00, scaled[15:10]}]) :
                        step_t'(STEPS8[scaled[23:18] != 0 ? 8'd255 : scaled[17:10]]);
        up      = {1'b0, scaled[9:0]} >= st.next_from;
        p_next  = {follow(p, neg, st.next_level, cur_scale), follow(p, neg, st.level, cur_scale)};
    end

    assign plain_next = d.first ? next_plain : cur_plain;

    always_ff @(posedge clk) begin
        if (ce) begin
            x <= d.x;
            if (d.first) begin
                cur_scale <= next_scale[2:0];
                cur_plain <= next_plain;
            end
            p     <= p_next[up];
            code  <= six ? {2'b00, neg, st.number[4:0] + 5'(up)} : {neg, st.number + 7'(up)};
            scale <= {1'b0, cur_scale};
            plain <= cur_plain;
            if (plain_next || (d.first && d.restart)) p <= '0;
        end
    end

    logic unused;
    assign unused = &{1'b0, next_scale[3]};
endmodule
