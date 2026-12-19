// SPDX-License-Identifier: BSD-2-Clause
// Half-band decimator by 2. Unity gain, no backpressure. FOLD is the guaranteed number of
// clocks per output: input samples may be FOLD / 2 clocks apart, also in bursts. The latency
// is fixed, so outputs are never closer than FOLD clocks.
module pd_hb_decim #(
    parameter int RAILS = 4,
    parameter int W = 18,
    parameter int FOLD = 2
) (
    input  logic                    clk,
    input  logic                    rst,
    input  logic                    in_valid,
    input  logic [RAILS-1:0][W-1:0] in_data,
    output logic                    out_valid,
    output logic [RAILS-1:0][W-1:0] out_data
);
    localparam int HB_PAIRS = 12;  // of pd_hb_fir

    // Every second sample meets the side taps; the samples in between only ever meet the
    // centre tap, so for them a plain delay is enough.
    logic                    side;
    logic [RAILS-1:0][W-1:0] centre_line [HB_PAIRS];
    logic [HB_PAIRS-1:0]     centre_valid;

    always_ff @(posedge clk) begin
        if (rst) begin
            side         <= 1'b0;
            centre_valid <= '0;
        end else if (in_valid) begin
            side <= !side;
            if (!side) begin
                centre_valid <= {centre_valid[HB_PAIRS-2:0], 1'b1};
            end
        end
    end

    always_ff @(posedge clk) begin
        if (in_valid && !side) begin
            centre_line[0] <= in_data;
            for (int i = 1; i < HB_PAIRS; i++) begin
                centre_line[i] <= centre_line[i-1];
            end
        end
    end

    logic ready;

    pd_hb_fir #(
        .RAILS(RAILS), .W(W), .FOLD(FOLD), .SHIFT(18)
    ) u_fir (
        .clk      (clk),
        .rst      (rst),
        .ce       (1'b1),
        .ready    (ready),
        .in_valid (in_valid && side),
        .in_data  (in_data),
        .in_centre(centre_valid[HB_PAIRS-1] ? centre_line[HB_PAIRS-1] : '0),
        .out_valid(out_valid),
        .out_data (out_data)
    );

    a_spacing : assert property (@(posedge clk) disable iff (rst) in_valid && side |-> ready);
endmodule
