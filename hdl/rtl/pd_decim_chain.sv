// SPDX-License-Identifier: BSD-2-Clause
// Decimation by 1, 2, 4 or 8: up to three half-band stages, four rails with a common valid.
// A factor of 1 is a combinational feed-through. The input may be valid in every clock.
module pd_decim_chain (
    input  logic             clk,
    input  logic             rst,
    input  logic [1:0]       log2_factor,
    input  logic             in_valid,
    input  logic [3:0][15:0] in_data,   // 12 bits, sign extended
    output logic             out_valid,
    output logic [3:0][15:0] out_data   // 12 bits, sign extended
);
    // Between the stages: 12 bits, 4 fraction bits against accumulating rounding noise and
    // 2 bits of headroom for the overshoot of the filters.
    localparam int W = 18;
    localparam int GUARD = 4;
    localparam logic signed [W-GUARD:0] MAX = 2047;
    localparam logic signed [W-GUARD:0] MIN = -2048;

    logic [3:0]             stage_valid;
    logic [3:0][3:0][W-1:0] stage_data;

    assign stage_valid[0] = in_valid;
    for (genvar r = 0; r < 4; r++) begin : gen_in
        assign stage_data[0][r] = {in_data[r][W-GUARD-1:0], {GUARD{1'b0}}};
    end

    for (genvar s = 0; s < 3; s++) begin : gen_stage
        pd_hb_decim #(
            .RAILS(4), .W(W), .FOLD(2 << s)
        ) u_decim (
            .clk      (clk),
            .rst      (rst || int'(log2_factor) <= s),
            .in_valid (stage_valid[s]),
            .in_data  (stage_data[s]),
            .out_valid(stage_valid[s+1]),
            .out_data (stage_data[s+1])
        );
    end

    logic [3:0][W-1:0] wide;
    logic [3:0][15:0]  narrow;

    assign wide = stage_data[log2_factor];

    for (genvar r = 0; r < 4; r++) begin : gen_out
        logic                      up;
        logic signed [W-GUARD:0] rounded;  // one bit more than the integer part

        // Ties go to even: with only 4 fraction bits rounding them up would be a visible DC bias
        assign up = wide[r][GUARD-1] && (wide[r][GUARD-2:0] != '0 || wide[r][GUARD]);
        assign rounded = (W - GUARD + 1)'(signed'(wide[r][W-1:GUARD]))
                         + signed'((W - GUARD + 1)'(up));
        assign narrow[r] = rounded > MAX ? 16'sd2047 :
                           rounded < MIN ? -16'sd2048 : 16'(rounded);
    end

    assign out_valid = stage_valid[log2_factor];
    assign out_data  = log2_factor == 2'd0 ? in_data : narrow;
endmodule
