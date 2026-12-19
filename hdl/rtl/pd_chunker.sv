// SPDX-License-Identifier: BSD-2-Clause
// Cuts the word stream into payloads of payload_words and accepts or drops each one whole.
//
// The decision is taken on the first word: allowed, room in the data FIFO for the complete
// payload and room for its descriptor. An accepted payload takes the next seq; a dropped one
// only advances offset and counts in overflows. The descriptor follows the last data word, so
// the reader that sees it may rely on the data.
//
// The cycle in which enable rises restarts the numbering and ignores its word. If enable falls
// inside an accepted payload, its words stay in the data FIFO without a descriptor: the owner
// of the FIFOs must empty them before the next rise.
module pd_chunker #(
    parameter int FIFO_DEPTH = 4096,
    parameter int PEND_AW = 2  // log2 of the descriptors waiting for a checksum or for room
) (
    input  logic                        clk,
    input  logic                        rst,
    input  logic                        enable,
    input  logic                        allowed,
    input  logic                        clear,          // zeroes overflows only
    input  logic [10:0]                 payload_words,  // static while enable = 1
    input  logic                        in_valid,
    input  logic [63:0]                 in_data,
    output logic                        fifo_w_en,
    output logic [63:0]                 fifo_w_data,
    input  logic                        fifo_w_full,
    input  logic [$clog2(FIFO_DEPTH):0] fifo_w_level,   // includes every word written before
    output logic                        desc_w_en,
    output pd_pkg::rx_desc_t            desc_w_data,
    input  logic                        desc_w_full,
    output logic [63:0]                 overflows
);
    localparam int PEND = 1 << PEND_AW;
    localparam int CSUM_LATENCY = 5;

    logic        enable_q;
    logic        rise;
    logic        take;
    logic        first;
    logic        accept;
    logic        write;
    logic        last;
    logic        in_chunk;
    logic        keep;       // the payload in progress was accepted
    logic [10:0] idx;
    logic [10:0] cur_idx;
    logic [10:0] last_idx;
    logic [31:0] seq;
    logic [63:0] offset;
    logic        space_ok;

    // Descriptors from the first word of the payload (a slot is reserved, so an accepted payload
    // always gets its descriptor out) until the checksum is known and the FIFO takes them.
    logic [95:0]      pend_meta[PEND];
    logic [15:0]      pend_csum[PEND];
    logic [PEND_AW:0] pend_w;
    logic [PEND_AW:0] pend_c;
    logic [PEND_AW:0] pend_r;
    logic [PEND_AW:0] pend_n;

    logic [15:0]             sum;
    logic                    sum_valid;
    logic [CSUM_LATENCY-1:0] tags;       // forget the sums that precede a restart
    logic                    sum_ready;

    assign rise    = enable && !enable_q;
    assign take    = enable && enable_q && in_valid;
    assign first   = take && !in_chunk;
    assign cur_idx = in_chunk ? idx : '0;
    assign last    = cur_idx == last_idx;

    assign space_ok = 32'(fifo_w_level) + 32'(payload_words) <= 32'(FIFO_DEPTH);
    assign pend_n   = pend_w - pend_r;
    assign accept   = allowed && space_ok && !fifo_w_full && !desc_w_full && !pend_n[PEND_AW];
    assign write    = take && (in_chunk ? keep : accept);

    assign fifo_w_en   = write;
    assign fifo_w_data = in_data;

    pd_csum u_csum (
        .clk       (clk),
        .valid     (write),
        .data      (in_data),
        .clear     (first),
        .last      (write && last),
        .sum       (sum),
        .sum_valid (sum_valid)
    );

    assign sum_ready   = sum_valid && tags[CSUM_LATENCY-1];
    assign desc_w_en   = pend_c != pend_r && !desc_w_full;
    assign desc_w_data = {pend_csum[pend_r[PEND_AW-1:0]], pend_meta[pend_r[PEND_AW-1:0]]};

    always_ff @(posedge clk) begin
        if (first && accept) pend_meta[pend_w[PEND_AW-1:0]] <= {offset, seq};
        if (sum_ready) pend_csum[pend_c[PEND_AW-1:0]] <= sum;
    end

    always_ff @(posedge clk) begin
        enable_q <= enable;
        last_idx <= payload_words - 1'b1;
        tags     <= {tags[CSUM_LATENCY-2:0], write && last};

        if (first && accept) pend_w <= pend_w + 1'b1;
        if (sum_ready) pend_c <= pend_c + 1'b1;
        if (desc_w_en) pend_r <= pend_r + 1'b1;

        if (take) begin
            in_chunk <= !last;
            idx      <= cur_idx + 1'b1;
        end else if (!enable) begin
            in_chunk <= 1'b0;
        end
        if (first) begin
            keep   <= accept;
            offset <= offset + 64'({payload_words, 3'b000});
            if (accept) seq <= seq + 1'b1;
        end
        overflows <= (clear ? '0 : overflows) + 64'(first && !accept);

        if (rise || rst) begin
            tags      <= '0;
            pend_w    <= '0;
            pend_c    <= '0;
            pend_r    <= '0;
            in_chunk  <= 1'b0;
            keep      <= 1'b0;
            offset    <= '0;
            seq       <= '0;
            overflows <= '0;
        end
        if (rst) enable_q <= 1'b0;
    end
endmodule
