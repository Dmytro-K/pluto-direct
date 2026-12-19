// SPDX-License-Identifier: BSD-2-Clause
// TX player (dac clock): decides when a burst starts and ends, feeds the unpacker with words of
// the stream (lost ones as zeros) and accounts for every sample the DAC asks for.
//
// Descriptors are read ahead and merged into segments, because a burst shorter than the start
// level has to begin as soon as its last datagram (EOB) is in the FIFO, behind any number of
// other datagrams.
//
// An underflow does not discard anything: what is already in the pipeline stays there, so the
// stream continues after the hole exactly where it stopped, at the same CS12 packet phase.
module pd_tx_player #(
    parameter int FIFO_AW       = 15,
    parameter int START_TIMEOUT = 1 << 19,  // clocks without a new datagram
    parameter int SEG_AW        = 5         // read-ahead: segments, not datagrams
) (
    input  logic               clk,
    input  logic               rst,
    input  logic               run,         // 0: reset the state and discard the FIFO contents
    input  logic [FIFO_AW:0]   start_level,
    input  logic [7:0]         flush_len,   // zero samples that push a burst out of the filter

    input  logic               fifo_valid,
    input  logic [63:0]        fifo_data,
    output logic               fifo_ready,
    input  logic [FIFO_AW:0]   fifo_level,
    input  logic               desc_valid,
    input  pd_pkg::tx_desc_t   desc_data,
    output logic               desc_ready,

    output logic               pipe_rst,    // unpacker, interpolator and prefetch FIFO
    output logic               word_valid,
    output logic [63:0]        word_data,
    input  logic               word_ready,
    input  logic               unpack_busy,
    output logic               flush_valid,
    input  logic               flush_ready,

    input  logic               pre_valid,   // the prefetch FIFO has a sample
    input  logic               pre_primed,  // ... and enough of them to start
    input  logic               dac_ask,
    output logic               pre_pop,     // answer dac_ask with a sample, otherwise with zeros
    output pd_pkg::tx_out_stats_t stats
);
    // All words of a segment are in the FIFO, so FIFO_AW + 1 bits would do; one more for margin
    localparam int LEN_W = FIFO_AW + 2;
    localparam int PLAYABLE_W = SEG_AW + 23;
    localparam int TIMER_W = $clog2(START_TIMEOUT + 1);

    typedef struct packed {
        logic             eob;
        logic [44:0]      pos;  // stream offset in words, where the gap begins
        logic [23:0]      gap;
        logic [LEN_W-1:0] len;
    } seg_t;

    typedef enum logic [1:0] {
        IDLE,
        PRIME,  // the pipeline fills, the DAC still gets zeros
        PLAY
    } state_t;

    logic pipe_rst_q = 1'b1;
    assign pipe_rst = pipe_rst_q;

    state_t state = IDLE;
    logic   run_q = 1'b0;
    logic   active;

    always_ff @(posedge clk) run_q <= run && !rst;
    assign active = run && run_q;

    // Read-ahead: descriptors -> tail (merges) -> queue -> cur (being played)
    (* ram_style = "distributed" *) logic [$bits(seg_t)-1:0] queue[1 << SEG_AW];
    logic [SEG_AW:0] q_w = '0;
    logic [SEG_AW:0] q_r = '0;
    logic            q_valid, q_full, q_push, q_pop;

    seg_t        tail;
    logic [44:0] tail_end;
    logic        tail_valid = 1'b0;
    logic        tail_take;

    seg_t        cur;
    logic        cur_valid = 1'b0;
    logic        cur_load, cur_done;

    logic        mergeable, desc_take, merge;
    logic [44:0] desc_end;

    assign q_valid = q_w != q_r;
    assign q_full  = (q_w - q_r) == (SEG_AW + 1)'(1 << SEG_AW);

    assign mergeable = !tail.eob && desc_data.gap_words == 0 && desc_data.offset_words == tail_end;
    assign desc_end  = desc_data.offset_words + 45'(desc_data.len_words);
    assign cur_load  = !cur_valid || cur_done;
    assign q_pop     = cur_load && q_valid;
    assign tail_take = cur_load && !q_valid && tail_valid;
    assign desc_take = active && desc_valid && desc_ready;
    assign merge     = desc_take && tail_valid && !tail_take && mergeable;
    assign q_push    = desc_take && tail_valid && !tail_take && !mergeable;

    // With run = 0 the FIFOs are emptied here
    assign desc_ready = !rst && (!run || (run_q && (!tail_valid || tail_take || mergeable ||
                                                   !q_full)));

    always_ff @(posedge clk) begin
        if (q_push) queue[q_w[SEG_AW-1:0]] <= tail;
    end

    always_ff @(posedge clk) begin
        if (merge) begin
            tail.len <= tail.len + LEN_W'(desc_data.len_words);
            tail.eob <= desc_data.eob;
            tail_end <= desc_end;
        end else if (desc_take) begin
            tail.eob <= desc_data.eob;
            tail.pos <= desc_data.offset_words - 45'(desc_data.gap_words);
            tail.gap <= desc_data.gap_words;
            tail.len <= LEN_W'(desc_data.len_words);
            tail_end <= desc_end;
        end
        if (!active) begin
            tail_valid <= 1'b0;
            q_w        <= '0;
            q_r        <= '0;
        end else begin
            if (desc_take) tail_valid <= 1'b1;
            else if (tail_take) tail_valid <= 1'b0;
            q_w <= q_w + (SEG_AW + 1)'(q_push);
            q_r <= q_r + (SEG_AW + 1)'(q_pop);
        end
    end

    // Feeder: one word per clock, across segments too
    logic feed, in_gap, word_take;
    logic eob_fed = 1'b0;  // the last word of the burst went to the unpacker
    logic [7:0] flush_n = '0;
    logic flushed;
    logic burst_end;

    assign feed       = active && state != IDLE && !eob_fed;
    assign in_gap     = cur.gap != 0;
    assign word_valid = feed && cur_valid && (in_gap || fifo_valid);
    assign word_data  = in_gap ? 64'd0 : fifo_data;
    assign word_take  = word_valid && word_ready;
    assign cur_done   = word_take && !in_gap && cur.len == LEN_W'(1);
    assign fifo_ready = !rst && (!run || (feed && cur_valid && !in_gap && word_ready));

    assign flush_valid = active && state != IDLE && eob_fed && !unpack_busy && !flushed;
    assign flushed     = eob_fed && flush_n == flush_len;

    logic [44:0] pos = '0;

    always_ff @(posedge clk) begin
        if (cur_load) begin
            cur <= q_valid ? seg_t'(queue[q_r[SEG_AW-1:0]]) : tail;
        end else if (word_take) begin
            if (in_gap) cur.gap <= cur.gap - 1'b1;
            else cur.len <= cur.len - 1'b1;
        end
        if (!active) begin
            cur_valid <= 1'b0;
            eob_fed   <= 1'b0;
            flush_n   <= '0;
        end else begin
            if (cur_load) cur_valid <= q_valid || tail_valid;
            if (burst_end) begin
                eob_fed <= 1'b0;
                flush_n <= '0;
            end else begin
                if (cur_done && cur.eob) eob_fed <= 1'b1;
                if (flush_valid && flush_ready) flush_n <= flush_n + 1'b1;
            end
        end
    end

    // pos survives run = 0, as all counters do. A segment normally begins where the last one
    // ended; it does not after a loss too long to be played as zeros.
    logic new_run;
    logic pos_synced = 1'b0;  // pos already follows cur
    assign new_run = run && !run_q;

    always_ff @(posedge clk) begin
        if (rst || new_run) pos <= '0;
        else if (active && cur_valid && !pos_synced) pos <= cur.pos + 45'(word_take);
        else if (word_take) pos <= pos + 1'b1;
        pos_synced <= active && !cur_load;
    end

    // Output side
    logic [SEG_AW+1:0]  eob_n = '0;  // EOBs read ahead and not played yet
    // Words that can be played now: gaps plus the data whose descriptors have been read. The
    // width holds a read-ahead full of the longest gaps (2^21 words).
    logic [PLAYABLE_W-1:0] playable = '0;
    logic               level_ok;
    logic [TIMER_W-1:0] timer = '0;
    logic               timeout;
    logic [7:0]         prime_n = '0;
    logic               start;
    logic               underflow;
    logic               in_hole = 1'b0;

    assign timeout = timer == TIMER_W'(START_TIMEOUT);
    // fifo_level also counts a datagram still being written, which can not be played before its
    // descriptor comes. Starting on it would end in an underflow if the ones before it are short.
    // With the read-ahead full no more descriptors can be counted.
    // Gaps count, because a host that lost most of its window waits for playback to move: without
    // them one late datagram per stall time would have to fill the FIFO, which takes a second.
    assign level_ok  = playable >= PLAYABLE_W'(start_level) || (q_full && fifo_level >= start_level);
    assign start     = !pipe_rst && (eob_n != 0 || timeout || (cur_valid && level_ok));
    assign pre_pop   = active && state == PLAY && dac_ask && pre_valid;
    assign burst_end = active && state == PLAY && dac_ask && !pre_valid && flushed;
    assign underflow = active && state == PLAY && dac_ask && !pre_valid && !flushed;

    always_ff @(posedge clk) begin
        pipe_rst_q <= rst || !run || burst_end;
        if (!active) begin
            state    <= IDLE;
            eob_n    <= '0;
            playable <= '0;
            timer    <= '0;
            prime_n  <= '0;
        end else begin
            playable <= playable - PLAYABLE_W'(word_take);
            if (desc_take) begin
                playable <= playable + PLAYABLE_W'(desc_data.len_words) +
                            PLAYABLE_W'(desc_data.gap_words) - PLAYABLE_W'(word_take);
            end
            eob_n <= eob_n + (SEG_AW + 2)'(desc_take && desc_data.eob) -
                     (SEG_AW + 2)'(burst_end);

            // pre_valid: samples that came out of the pipeline right after an underflow
            if (state != IDLE || desc_take || !(cur_valid || pre_valid)) timer <= '0;
            else if (!timeout) timer <= timer + 1'b1;

            case (state)
                IDLE: begin
                    prime_n <= '0;
                    if (start) state <= PRIME;
                end
                // The limit is for data too short to get through the filter: it has to end as
                // an underflow and not to hang here
                PRIME: begin
                    prime_n <= prime_n + 1'b1;
                    if (pre_primed || flushed || &prime_n) state <= PLAY;
                end
                default: begin
                    if (burst_end || underflow) state <= IDLE;
                end
            endcase
        end
    end

    logic [31:0] underflows = '0;
    logic [63:0] underflow_samples = '0;

    always_ff @(posedge clk) begin
        if (rst || new_run) begin
            underflows        <= '0;
            underflow_samples <= '0;
            in_hole           <= 1'b0;
        end else if (!run) begin
            in_hole <= 1'b0;
        end else begin
            if (underflow) begin
                underflows <= underflows + 1'b1;
                in_hole    <= 1'b1;
            end else if (state == PLAY) begin
                in_hole <= 1'b0;
            end
            if (underflow || (in_hole && state != PLAY && dac_ask)) begin
                underflow_samples <= underflow_samples + 1'b1;
            end
        end
    end

    always_ff @(posedge clk) begin
        stats.consumed          <= {16'd0, pos, 3'd0};
        stats.fill              <= 32'({fifo_level, 3'd0});
        stats.underflows        <= underflows;
        stats.underflow_samples <= underflow_samples;
        stats.running           <= active && state != IDLE;
    end
endmodule
