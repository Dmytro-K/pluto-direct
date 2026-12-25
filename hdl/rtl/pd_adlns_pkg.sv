// SPDX-License-Identifier: BSD-2-Clause
// Tables of ADLNS8-B32 and ADLNS6-B32 (section 2 of docs/design.md). The levels are those of lodec
// (github.com/Dmytro-K/lodec); the C++ side is SoapyPlutoPAPR/iqnet/adlns.cpp.
/* verilator lint_off UNUSEDPARAM */
package pd_adlns_pkg;

    localparam int SAMPLES = 32;  // of one rail in a block

    // pd_adlns_rail_enc: samples wait for the whole block and the choice of its scale, and spend
    // two more clocks in the loop and in the register of the code
    localparam int ENC_DELAY   = SAMPLES + 5;
    localparam int ENC_LATENCY = ENC_DELAY + 2;

    typedef logic [17:0] level_t;  // Q8.10

    // Levels above the linear part: 64 * (65/64)^n in Q8.8, 16 * (17/16)^n in Q6.10. The
    // first one written has the highest index.
    localparam logic [62:0][15:0] LEVELS8 = {
        16'd16640, 16'd16900, 16'd17164, 16'd17432, 16'd17705, 16'd17981, 16'd18262, 16'd18548,
        16'd18837, 16'd19132, 16'd19431, 16'd19734, 16'd20043, 16'd20356, 16'd20674, 16'd20997,
        16'd21325, 16'd21658, 16'd21997, 16'd22340, 16'd22689, 16'd23044, 16'd23404, 16'd23770,
        16'd24141, 16'd24518, 16'd24901, 16'd25290, 16'd25686, 16'd26087, 16'd26494, 16'd26908,
        16'd27329, 16'd27756, 16'd28190, 16'd28630, 16'd29077, 16'd29532, 16'd29993, 16'd30462,
        16'd30938, 16'd31421, 16'd31912, 16'd32411, 16'd32917, 16'd33431, 16'd33954, 16'd34484,
        16'd35023, 16'd35570, 16'd36126, 16'd36691, 16'd37264, 16'd37846, 16'd38438, 16'd39038,
        16'd39648, 16'd40268, 16'd40897, 16'd41536, 16'd42185, 16'd42844, 16'd43513
    };
    localparam logic [14:0][15:0] LEVELS6 = {
        16'd17408, 16'd18496, 16'd19652, 16'd20880, 16'd22185, 16'd23572, 16'd25045, 16'd26610,
        16'd28274, 16'd30041, 16'd31918, 16'd33913, 16'd36033, 16'd38285, 16'd40677
    };

    function automatic level_t level(input logic six, input int n);
        if (six) level = n <= 16 ? level_t'(n << 10) : level_t'(LEVELS6[n > 31 ? 0 : 31 - n]);
        else level = n <= 64 ? level_t'(n << 10) : {LEVELS8[127 - n], 2'b00};
    endfunction

    // The smallest error that is closer to level n than to n - 1
    function automatic int threshold(input logic six, input int n);
        if (n <= (six ? 16 : 64)) threshold = (2 * n - 1) << 9;
        else threshold = (int'(level(six, n - 1)) + int'(level(six, n)) + 1) / 2;
    endfunction

    // Quantizer, by the integer part of the scaled error. Levels are at least 1 apart, so there
    // are two candidates: number, and the next one if the fraction reaches next_from.
    typedef struct packed {
        logic [6:0]  number;
        logic [10:0] next_from;
        level_t      level;
        level_t      next_level;
    } step_t;

    localparam int STEP_W = $bits(step_t);
    typedef logic [255:0][STEP_W-1:0] steps_t;
    typedef logic [127:0][17:0] levels_t;

    function automatic steps_t build_steps(input logic six);
        automatic int n = 0;
        automatic int top = six ? 31 : 127;
        for (int whole = 0; whole < 256; whole++) begin
            automatic step_t s;
            while (n < top && threshold(six, n + 1) <= whole << 10) n++;
            s.number     = 7'(n);
            s.level      = level(six, n);
            s.next_level = level(six, n < top ? n + 1 : n);
            s.next_from  = 11'd1024;
            if (n < top && threshold(six, n + 1) < (whole + 1) << 10) begin
                s.next_from = 11'(threshold(six, n + 1) - (whole << 10));
            end
            build_steps[whole] = s;
        end
    endfunction

    function automatic levels_t build_levels(input logic six);
        for (int n = 0; n < 128; n++) build_levels[n] = level(six, six ? n % 32 : n);
    endfunction

    localparam steps_t  STEPS8 = build_steps(1'b0);
    localparam steps_t  STEPS6 = build_steps(1'b1);
    localparam levels_t LEVEL8 = build_levels(1'b0);
    localparam levels_t LEVEL6 = build_levels(1'b1);

    // Largest magnitude a scale reaches with the top level
    function automatic int reach(input logic six, input int scale);
        reach = int'((longint'(level(six, six ? 31 : 127)) << scale) >> 10);
    endfunction

    // The prediction from the previous reconstructed sample
    function automatic logic signed [15:0] predict(input logic signed [15:0] y);
        predict = y - 16'((17'(y) + 17'sd8) >>> 4);
    endfunction

endpackage
/* verilator lint_on UNUSEDPARAM */
