// SPDX-License-Identifier: BSD-2-Clause
// 64-bit words of the TX stream (first byte on the wire in [7:0]) to samples: four 16-bit rails
// {QB, IB, QA, IA}, full scale. Sustains one sample per clock for every format.
module pd_tx_unpack (
    input  logic             clk,
    input  logic             rst,       // a burst starts with a new CS12 packet
    input  pd_pkg::fmt_t     format,
    input  logic             two_ch,
    input  logic             ch_sel,    // channel of a one-channel stream
    input  logic             in_valid,
    output logic             in_ready,
    input  logic [63:0]      in_data,
    output logic             out_valid,
    input  logic             out_ready,
    output logic [3:0][15:0] out_data,
    output logic             busy       // samples are left inside
);
    import pd_pkg::*;

    logic             w_valid = 1'b0;
    logic [63:0]      w_data;
    logic             half = 1'b0;      // second half of the word, one channel only
    logic [1:0]       phase = '0;       // CS8: [0] second sample; CS12: sample number modulo 4
    logic             o_valid = 1'b0;
    logic [3:0][15:0] o_data;

    // A unit carries 16 bits for every rail of a CS16 or CS12 stream, or two CS8 samples. One
    // channel fills only the low half of it.
    logic [63:0]      unit;
    logic             unit_done, take, word_done;
    logic [3:0][11:0] rem_q;            // CS12 bits left over from the previous unit
    logic [3:0][11:0] rem_d;
    logic [3:0][15:0] sample;

    assign unit      = (half && !two_ch) ? {32'd0, w_data[63:32]} : w_data;
    assign take      = w_valid && (!o_valid || out_ready);
    assign word_done = take && unit_done && (two_ch || half);
    assign in_ready  = !w_valid || word_done;
    assign busy      = w_valid || o_valid;

    always_comb begin
        sample    = '0;
        rem_d     = '0;
        unit_done = 1'b1;
        case (format)
            FMT_CS8: begin
                unit_done = phase[0];
                for (int i = 0; i < 4; i++) begin
                    if (two_ch) sample[i] = {unit[(phase[0] ? 32 : 0) + 8*i +: 8], 8'd0};
                    else if (i < 2) sample[i] = {unit[(phase[0] ? 16 : 0) + 8*i +: 8], 8'd0};
                end
            end
            FMT_CS12: begin
                // Three units of 16 bits hold four samples, most significant bit first
                unit_done = phase != 2'd2;
                for (int i = 0; i < 4; i++) begin
                    logic [15:0] be;
                    be = {unit[16*i +: 8], unit[16*i + 8 +: 8]};
                    case (phase)
                        2'd0: sample[i] = {be[15:4], 4'd0};
                        2'd1: sample[i] = {rem_q[i][3:0], be[15:8], 4'd0};
                        2'd2: sample[i] = {rem_q[i][7:0], be[15:12], 4'd0};
                        default: sample[i] = {be[11:0], 4'd0};
                    endcase
                    rem_d[i] = be[11:0];
                end
            end
            default: begin
                for (int i = 0; i < 4; i++) sample[i] = unit[16*i +: 16];
            end
        endcase
    end

    always_ff @(posedge clk) begin
        if (in_valid && in_ready) w_data <= in_data;
        if (take) begin
            rem_q <= rem_d;
            if (two_ch) o_data <= sample;
            else if (ch_sel) o_data <= {sample[1:0], 32'd0};
            else o_data <= {32'd0, sample[1:0]};
        end
        if (rst) begin
            w_valid <= 1'b0;
            half    <= 1'b0;
            phase   <= '0;
            o_valid <= 1'b0;
        end else begin
            if (in_ready) w_valid <= in_valid;
            if (take) begin
                o_valid <= 1'b1;
                phase   <= phase + 1'b1;
                if (unit_done) half <= !half && !two_ch;
            end else if (out_ready) begin
                o_valid <= 1'b0;
            end
        end
    end

    assign out_valid = o_valid;
    assign out_data  = o_data;
endmodule
