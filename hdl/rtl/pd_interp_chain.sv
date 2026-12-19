// SPDX-License-Identifier: BSD-2-Clause
// Interpolation by 1, 2, 4 or 8: up to three half-band stages, four rails. Holds one output per
// clock at every factor. A factor of 1 is a combinational feed-through.
module pd_interp_chain (
    input  logic             clk,
    input  logic             rst,
    input  logic [1:0]       log2_factor,
    input  logic             in_valid,
    output logic             in_ready,
    input  logic [3:0][15:0] in_data,
    output logic             out_valid,
    input  logic             out_ready,
    output logic [3:0][15:0] out_data
);
    // Between the stages: 16 bits, 1 fraction bit and 1 bit of headroom for overshoot
    localparam int W = 18;

    // Stage s runs at the output rate divided by 2^s; the input enters at the slowest one used
    logic [3:0]             link_valid, link_ready;
    logic [3:0][3:0][W-1:0] link_data;
    logic [3:0][W-1:0]      in_wide;

    for (genvar r = 0; r < 4; r++) begin : gen_in
        assign in_wide[r] = {in_data[r][15], in_data[r], 1'b0};
    end

    assign link_valid[3] = 1'b0;
    assign link_data[3]  = '0;

    for (genvar s = 0; s < 3; s++) begin : gen_stage
        logic is_first;
        assign is_first = int'(log2_factor) == s + 1;

        pd_hb_interp #(
            .RAILS(4), .W(W), .FOLD(2 << s)
        ) u_interp (
            .clk      (clk),
            .rst      (rst || int'(log2_factor) <= s),
            .in_valid (is_first ? in_valid : link_valid[s+1]),
            .in_ready (link_ready[s+1]),
            .in_data  (is_first ? in_wide : link_data[s+1]),
            .out_valid(link_valid[s]),
            .out_ready(link_ready[s]),
            .out_data (link_data[s])
        );
    end

    assign link_ready[0] = out_ready;
    assign in_ready      = link_ready[log2_factor];

    logic [3:0][15:0] narrow;

    for (genvar r = 0; r < 4; r++) begin : gen_out
        logic signed [W-1:0] rounded;

        // Ties go to even: with one fraction bit half of all values are ties
        assign rounded = W'(signed'(link_data[0][r][W-1:1]))
                         + W'(link_data[0][r][0] && link_data[0][r][1]);
        assign narrow[r] = rounded > 18'sd32767 ? 16'h7fff :
                           rounded < -18'sd32768 ? 16'h8000 : rounded[15:0];
    end

    assign out_valid = log2_factor == 2'd0 ? in_valid : link_valid[0];
    assign out_data  = log2_factor == 2'd0 ? in_data : narrow;
endmodule
