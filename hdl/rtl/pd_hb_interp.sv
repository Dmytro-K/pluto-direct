// SPDX-License-Identifier: BSD-2-Clause
// Half-band interpolator by 2, a valid/ready stream. Unity gain. Takes one input per FOLD
// clocks and spreads its two outputs evenly over them, so a following stage with half the
// FOLD is never kept waiting. A blocked output freezes the whole stage.
module pd_hb_interp #(
    parameter int RAILS = 4,
    parameter int W = 18,
    parameter int FOLD = 2
) (
    input  logic                    clk,
    input  logic                    rst,
    input  logic                    in_valid,
    output logic                    in_ready,
    input  logic [RAILS-1:0][W-1:0] in_data,
    output logic                    out_valid,
    input  logic                    out_ready,
    output logic [RAILS-1:0][W-1:0] out_data
);
    localparam int HB_PAIRS = 12;  // of pd_hb_fir

    localparam int FIR_LATENCY = FOLD + 6;
    localparam int GAP_W = $clog2(FOLD);

    logic ce, accept, fir_ready;

    assign ce       = !out_valid || out_ready;
    assign in_ready = ce && fir_ready;
    assign accept   = in_valid && in_ready;

    logic                    mid_valid;
    logic [RAILS-1:0][W-1:0] mid;

    // Samples between the input instants
    pd_hb_fir #(
        .RAILS(RAILS), .W(W), .FOLD(FOLD), .SHIFT(17)
    ) u_fir (
        .clk      (clk),
        .rst      (rst),
        .ce       (ce),
        .ready    (fir_ready),
        .in_valid (accept),
        .in_data  (in_data),
        .in_centre('0),
        .out_valid(mid_valid),
        .out_data (mid)
    );

    // Samples at the input instants only meet the centre tap: delay by half the filter, then by
    // the latency of the FIR
    logic [RAILS-1:0][W-1:0] centre_line [HB_PAIRS-1];
    logic [HB_PAIRS-2:0]     centre_valid;
    logic [RAILS-1:0][W-1:0] align [FIR_LATENCY];

    always_ff @(posedge clk) begin
        if (rst) begin
            centre_valid <= '0;
        end else if (accept) begin
            centre_valid <= {centre_valid[HB_PAIRS-3:0], 1'b1};
        end
    end

    always_ff @(posedge clk) begin
        if (accept) begin
            centre_line[0] <= in_data;
            for (int i = 1; i < HB_PAIRS - 1; i++) begin
                centre_line[i] <= centre_line[i-1];
            end
        end
        if (ce) begin
            align[0] <= centre_valid[HB_PAIRS-2] ? centre_line[HB_PAIRS-2] : '0;
            for (int i = 1; i < FIR_LATENCY; i++) begin
                align[i] <= align[i-1];
            end
        end
    end

    logic                    pend;
    logic [GAP_W-1:0]        gap;
    logic [RAILS-1:0][W-1:0] held;

    always_ff @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
            pend      <= 1'b0;
            gap       <= '0;
        end else if (ce) begin
            out_valid <= mid_valid;
            gap       <= gap + GAP_W'(1);
            if (mid_valid) begin
                pend <= 1'b1;
                gap  <= '0;
            end else if (pend && gap == GAP_W'(FOLD / 2 - 1)) begin
                out_valid <= 1'b1;
                pend      <= 1'b0;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (ce) begin
            if (mid_valid) begin
                out_data <= mid;
                held     <= align[FIR_LATENCY-1];
            end else begin
                out_data <= held;
            end
        end
    end
endmodule
