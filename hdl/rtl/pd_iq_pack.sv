// SPDX-License-Identifier: MIT
// Packs one I/Q channel into two 16-bit words for util_cpack2. Little endian: the low byte of
// out_i is the first one in the stream, then out_i high, out_q low, out_q high.
//
//   CS16  words pass unchanged
//   CS8   {Q, I} in out_i, rounded to 8 bits with the rounding error fed back (noise shaping)
//   CS12  bursts of 6 words, 8 samples each: I and Q are two big endian bit streams. Every
//         BURSTS_PER_SYNC-th burst is replaced by a fixed pattern and a counter, from which
//         the receiver finds the burst alignment.
module pd_iq_pack #(
    parameter int BURSTS_PER_SYNC = 32768
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        flush,     // drop everything: the format changes
    input  logic        resync,    // drop collected samples, but finish the burst on its way out
    input  logic        en_i,      // both: CS16, I only: CS8, Q only: CS12
    input  logic        en_q,
    input  logic        in_valid,
    input  logic [15:0] in_i,
    input  logic [15:0] in_q,
    output logic        out_valid,
    output logic [15:0] out_i,
    output logic [15:0] out_q
);
    localparam int BURST_W = $clog2(BURSTS_PER_SYNC);

    // Bytes in stream order, first one in the top bits
    localparam logic [95:0] SYNC_I = 96'ha15c_d2c5_379a_e1f0_567d_0000;
    localparam logic [79:0] SYNC_Q = 80'h1eab_ef12_4d6b_8a3c_9124;

    // CS8. The error is clamped where the next sum could leave the 9 bits of the rounded value:
    // a signal stuck at positive full scale would otherwise flip the sign of the output.
    localparam logic signed [12:0] ERR_MAX = 13'sd2040;

    typedef struct packed {
        logic signed [7:0]  value;
        logic signed [12:0] err;
    } shaped_t;

    function automatic shaped_t shape(input logic signed [11:0] x, input logic signed [12:0] err);
        logic signed [13:0] acc, rest;
        logic signed [9:0]  rounded;
        acc     = 14'(x) + 14'(err);
        rounded = 10'((acc + 14'sd8) >>> 4);
        shape.value = rounded > 10'sd127 ? 8'sd127 :
                      rounded < -10'sd128 ? -8'sd128 : rounded[7:0];
        rest      = acc - (14'(shape.value) <<< 4);
        shape.err = rest > 14'(ERR_MAX) ? ERR_MAX : 13'(rest);
    endfunction

    logic signed [12:0] err_i, err_q;
    shaped_t            shaped_i, shaped_q;

    assign shaped_i = shape(in_i[11:0], err_i);
    assign shaped_q = shape(in_q[11:0], err_q);

    logic cs8, cs12;
    assign cs8  = en_i && !en_q;
    assign cs12 = !en_i && en_q;

    always_ff @(posedge clk) begin
        if (rst || flush || resync) begin
            err_i <= '0;
            err_q <= '0;
        end else if (cs8 && in_valid) begin
            err_i <= shaped_i.err;
            err_q <= shaped_q.err;
        end
    end

    // CS12. A burst leaves in 6 clocks and fills in 8 or more, so one output buffer is enough.
    logic [83:0]        fill_i, fill_q;
    logic [2:0]         fill_count;
    logic [95:0]        burst_i, burst_q;
    logic [2:0]         left;         // words of the burst still to send
    logic               burst_ready;
    logic [BURST_W-1:0] burst_count;
    logic               is_sync;
    logic [31:0]        sync_count, sync_next;

    assign burst_ready = cs12 && in_valid && fill_count == 3'd7;
    assign is_sync     = burst_count == BURST_W'(BURSTS_PER_SYNC - 1);
    assign sync_next   = sync_count + 32'd1;

    always_ff @(posedge clk) begin
        if (rst || flush || resync) begin
            fill_count  <= '0;
            burst_count <= '0;
        end else if (cs12 && in_valid) begin
            fill_count <= fill_count + 3'd1;
            if (burst_ready) begin
                burst_count <= is_sync ? '0 : burst_count + BURST_W'(1);
            end
        end

        if (rst) begin
            sync_count <= '0;
        end else if (burst_ready && is_sync && !flush && !resync) begin
            sync_count <= sync_next;
        end

        if (rst || flush) begin
            left <= '0;
        end else if (burst_ready && !resync) begin
            left <= 3'd6;
        end else if (left != '0) begin
            left <= left - 3'd1;
        end
    end

    always_ff @(posedge clk) begin
        if (in_valid) begin
            fill_i <= {fill_i[71:0], in_i[11:0]};
            fill_q <= {fill_q[71:0], in_q[11:0]};
        end
        if (burst_ready && !resync) begin
            burst_i <= {fill_i, in_i[11:0]};
            burst_q <= {fill_q, in_q[11:0]};
            if (is_sync) begin
                burst_i <= {SYNC_I[95:16], sync_next[7:0], sync_next[15:8]};
                burst_q <= {SYNC_Q, sync_next[23:16], sync_next[31:24]};
            end
        end else begin
            burst_i <= {burst_i[79:0], 16'h0};
            burst_q <= {burst_q[79:0], 16'h0};
        end
    end

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            out_valid <= 1'b0;
        end else if (cs12) begin
            out_valid <= left != '0;
        end else begin
            out_valid <= in_valid && en_i && !resync;
        end

        if (cs12) begin
            out_i <= {burst_i[87:80], burst_i[95:88]};
            out_q <= {burst_q[87:80], burst_q[95:88]};
        end else if (cs8) begin
            out_i <= {shaped_q.value, shaped_i.value};
            out_q <= '0;
        end else begin
            out_i <= in_i;
            out_q <= in_q;
        end
    end
endmodule
