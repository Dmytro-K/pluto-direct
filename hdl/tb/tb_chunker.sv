// SPDX-License-Identifier: BSD-2-Clause
// pd_chunker against a cycle-exact model of the accept/drop rule. The testbench owns both FIFOs
// and a framer that takes one descriptor and its payload at a time.
`timescale 1ns / 1ps
// With the default PEND_AW the pending queue never limits anything; -GPEND_AW=1 covers that rule.
module tb_chunker #(
    parameter int PEND_AW = 2
);
    localparam int FIFO_DEPTH = 4096;
    localparam int PEND = 1 << PEND_AW;
    localparam int DESC_LATENCY = 6;  // last word to descriptor, at most, while there is room

    logic clk = 0;
    always #5 clk = ~clk;

    logic             rst = 1, enable = 0, allowed = 1, clear = 0, in_valid = 0;
    logic [10:0]      payload_words = 3;
    logic [63:0]      in_data = 0;
    logic             fifo_w_en, desc_w_en;
    logic             fifo_w_full = 0, desc_w_full = 0;
    logic [63:0]      fifo_w_data, overflows;
    logic [12:0]      fifo_w_level = 0;
    pd_pkg::rx_desc_t desc_w_data;

    pd_chunker #(.FIFO_DEPTH(FIFO_DEPTH), .PEND_AW(PEND_AW)) dut (.*);

    function automatic logic [15:0] ones_add(logic [15:0] a, logic [15:0] b);
        logic [16:0] s = {1'b0, a} + {1'b0, b};
        return s[15:0] + 16'(s[16]);
    endfunction

    function automatic logic [15:0] add_word(logic [15:0] s, logic [63:0] w);
        for (int k = 0; k < 8; k += 2) s = ones_add(s, {w[8*k+:8], w[8*k+8+:8]});
        return s;
    endfunction

    // ---------------------------------------------------------------- FIFOs and framer

    int   fifo_depth = FIFO_DEPTH;  // a smaller FIFO is shown to the chunker as partly full
    int   desc_depth = 16;
    logic stall = 0;
    int   pop_pct = 100;
    logic [63:0]      data_q[$];
    pd_pkg::rx_desc_t desc_q[$];
    logic [63:0]      want_data[$];  // the same words, written by the model

    // ---------------------------------------------------------------- model

    logic             enable_q = 0;
    logic             in_chunk = 0, keep = 0;
    int               idx = 0, pend = 0, cycle = 0;
    logic [15:0]      sum;
    logic [31:0]      m_seq = 0;
    logic [63:0]      m_offset = 0, m_ovf = 0;
    pd_pkg::rx_desc_t cur, want_desc[$];
    int               last_cycle[$];
    int               accepted[$];  // indices of the accepted payloads since the last start
    int               chunk_n = 0, writes_n = 0, frames_n = 0;
    int               pend_full_n = 0, space_drops_n = 0, desc_drops_n = 0;

    function automatic void forget();
        in_chunk = 0;
        keep = 0;
        pend = 0;
        m_seq = 0;
        m_offset = 0;
        m_ovf = 0;
        chunk_n = 0;
        accepted.delete();
        want_desc.delete();
        last_cycle.delete();
        want_data.delete();
        data_q.delete();
        desc_q.delete();
    endfunction

    logic up = 0;  // registers are defined, first reset is over

    always @(posedge clk) if (up) begin : check
        automatic logic take = enable && enable_q && in_valid;
        automatic logic write = 0;
        automatic logic drop = 0;
        automatic int   free = fifo_depth - data_q.size();
        cycle <= cycle + 1;

        if (!rst && overflows != m_ovf) $fatal(1, "overflows %0d, not %0d", overflows, m_ovf);

        if (take) begin
            if (!in_chunk) begin
                automatic logic space = free >= payload_words;
                automatic logic room = desc_q.size() < desc_depth;
                keep = allowed && space && room && pend < PEND;
                if (allowed && !space) space_drops_n++;
                if (allowed && space && !room) desc_drops_n++;
                if (allowed && space && room && pend >= PEND) pend_full_n++;
                idx = 0;
                sum = 0;
                if (keep) begin
                    cur.seq = m_seq;
                    cur.offset = m_offset;
                    m_seq++;
                    accepted.push_back(chunk_n);
                end
                drop = !keep;
                m_offset += 8 * payload_words;
                chunk_n++;
            end
            write = keep;
            sum = add_word(sum, in_data);
            idx++;
            in_chunk = idx != payload_words;
        end else if (!enable) begin
            in_chunk = 0;
        end

        if (fifo_w_en !== write) $fatal(1, "cycle %0d: fifo_w_en %b, not %b", cycle, fifo_w_en,
                                        write);
        if (write) begin
            if (fifo_w_data != in_data) $fatal(1, "wrong fifo_w_data");
            if (fifo_w_full) $fatal(1, "write into a full FIFO");
            data_q.push_back(fifo_w_data);
            writes_n++;
        end
        if (desc_w_en) begin
            if (desc_w_full) $fatal(1, "descriptor into a full FIFO");
            if (want_desc.size() == 0) $fatal(1, "unexpected descriptor");
            if (desc_w_data != want_desc[0]) $fatal(1, "descriptor %h, not %h", desc_w_data,
                                                    want_desc[0]);
            void'(want_desc.pop_front());
            void'(last_cycle.pop_front());
            desc_q.push_back(desc_w_data);
        end else if (want_desc.size() != 0 && !desc_w_full
                     && cycle > last_cycle[0] + DESC_LATENCY + PEND) begin
            $fatal(1, "descriptor is missing");
        end
        // After the descriptor check: it can only follow the last word
        if (write && !in_chunk) begin
            cur.csum = sum;
            want_desc.push_back(cur);
            last_cycle.push_back(cycle);
        end
        pend += int'(drop == 0 && take && idx == 1 && keep) - int'(desc_w_en);
        m_ovf = (clear ? 0 : m_ovf) + 64'(drop);

        if (!stall && desc_q.size() != 0 && $urandom_range(99) < pop_pct) begin
            automatic pd_pkg::rx_desc_t d = desc_q.pop_front();
            automatic logic [15:0] s = 0;
            if (data_q.size() < payload_words) $fatal(1, "descriptor without data");
            for (int i = 0; i < payload_words; i++) s = add_word(s, data_q.pop_front());
            if (s != d.csum) $fatal(1, "payload and descriptor do not match");
            frames_n++;
        end

        if (rst || (enable && !enable_q)) forget();
        enable_q = enable && !rst;

        fifo_w_level <= 13'(data_q.size() + FIFO_DEPTH - fifo_depth);
        fifo_w_full  <= data_q.size() >= fifo_depth;
        desc_w_full  <= desc_q.size() >= desc_depth;
    end

    // ---------------------------------------------------------------- stimulus

    task automatic idle(int n = 1);
        repeat (n) begin
            in_valid <= 0;
            in_data  <= {$urandom, $urandom};
            @(posedge clk);
        end
    endtask

    task automatic words(int n, int gap_pct = 0);
        repeat (n) begin
            while ($urandom_range(99) < gap_pct) idle();
            in_valid <= 1;
            in_data  <= {$urandom, $urandom};
            @(posedge clk);
        end
        in_valid <= 0;
    endtask

    task automatic start(int pw);
        enable <= 0;
        payload_words <= 11'(pw);
        idle(4);
        enable <= 1;
        idle(2);
    endtask

    task automatic settle();
        stall <= 0;
        pop_pct = 100;
        idle(60);
        #1;
        if (want_desc.size() != 0 || desc_q.size() != 0) $fatal(1, "undelivered descriptors");
    endtask

    task automatic expect_counts(string what, int acc, longint ovf);
        if (accepted.size() != acc || overflows != 64'(ovf))
            $fatal(1, "%s: %0d accepted, %0d dropped; expected %0d and %0d", what,
                   accepted.size(), overflows, acc, ovf);
    endtask

    initial begin
        int f, w;
        idle(4);
        rst <= 0;
        up  <= 1;
        idle(2);

        // Disabled: nothing is written
        words(30);
        if (writes_n != 0) $fatal(1, "writes while disabled");

        // Payload sizes; 3 words are shorter than the checksum pipeline
        start(180);  words(180 * 6);        settle(); expect_counts("1440", 6, 0);
        if (data_q.size() != 0) $fatal(1, "words left");
        start(1119); words(1119 * 3);       settle(); expect_counts("8952", 3, 0);
        start(3);    words(3 * 200);        settle();
        if (PEND_AW == 2) expect_counts("24", 200, 0);
        start(180);  words(180 * 8, 50);    settle(); expect_counts("gaps", 8, 0);
        start(3);    words(3 * 100, 30);    settle();
        if (PEND_AW == 2) expect_counts("24 gaps", 100, 0);

        // Link lost inside payload 4 and back inside payload 9: whole payloads 5..9 are lost
        start(180);
        words(180 * 4 + 90, 20);
        allowed <= 0;
        words(180 * 5 - 40, 20);
        allowed <= 1;
        words(180 * 4 + 130, 20);
        settle();
        expect_counts("link", 9, 5);
        if (accepted[4] != 4 || accepted[5] != 10) $fatal(1, "wrong payloads dropped");

        start(30);
        repeat (40) begin
            allowed <= 1'($urandom);
            words($urandom_range(120, 5), 30);
        end
        allowed <= 1;
        settle();

        // Exactly as many payloads as fit, with a stalled reader
        for (int d = 60; d < 67; d++) begin
            fifo_depth = d;
            desc_depth = 64;
            start(3);
            stall <= 1;
            words(3 * 40);
            idle(10);
            if (PEND_AW == 2) expect_counts("space", d / 3, 40 - d / 3);
            settle();
        end

        // Data FIFO fills up and recovers
        fifo_depth = 1024;
        desc_depth = 16;
        start(180);
        words(180 * 2, 10);
        stall <= 1;
        words(180 * 13, 10);
        stall <= 0;
        words(180 * 15, 10);
        settle();
        if (overflows == 0 || accepted[$] != 29) $fatal(1, "no recovery after a full FIFO");

        // Descriptor FIFO full. Payload 2 starts while the descriptor of payload 1 is still in
        // the checksum pipeline, so it is accepted and its descriptor waits.
        fifo_depth = FIFO_DEPTH;
        desc_depth = 2;
        start(180);
        stall <= 1;
        words(180 * 6 + 10);
        stall <= 0;
        words(180 * 6 - 10);
        settle();
        expect_counts("desc", 8, 4);
        if (accepted[2] != 2 || accepted[3] != 7) $fatal(1, "wrong payloads dropped (desc)");

        // Short payloads against a slow reader and a tiny descriptor FIFO
        for (int i = 0; i < 40; i++) begin
            desc_depth = 1 + i % 2;
            start(3 + 3 * (i % 3));
            pop_pct = $urandom_range(60, 5);
            words(1200, 10 * (i % 4));
            settle();
        end
        if ((PEND_AW == 1 && pend_full_n == 0) || space_drops_n == 0 || desc_drops_n == 0)
            $fatal(1, "a drop reason was not covered: %0d %0d %0d", pend_full_n, space_drops_n,
                   desc_drops_n);
        desc_depth = 16;

        // clear touches overflows only, also in the cycle of a drop
        start(3);
        allowed <= 0;
        words(9);
        clear <= 1;
        words(1);
        clear <= 0;
        words(2);
        allowed <= 1;
        words(6);
        settle();
        expect_counts("clear", 2, 1);

        // Stop inside an accepted payload: nothing more is written while the input goes on, the
        // finished ones are delivered, the next start counts from zero
        start(180);
        words(180 * 3 + 50);
        enable <= 0;
        w = writes_n;
        words(40);
        #1;
        if (writes_n != w + 1 && writes_n != w) $fatal(1, "writes after the stop");
        settle();
        if (data_q.size() != 50) $fatal(1, "%0d orphan words", data_q.size());
        start(180);
        words(360);
        settle();
        expect_counts("restart", 2, 0);

        // Stop right after the last word: its descriptor still comes out
        start(3);
        f = frames_n;
        words(15);
        enable <= 0;
        settle();
        if (PEND_AW == 2 && frames_n != f + 5) $fatal(1, "descriptor lost by the stop");

        // Restart so quickly that old sums are still in the pipeline; a word in the cycle of
        // the rise is ignored
        for (int gap = 1; gap < 12; gap++) begin
            start(3);
            words(12);
            enable <= 0;
            idle(gap);
            enable <= 1;
            words(1 + 9);
            settle();
            if (PEND_AW == 2) expect_counts("quick restart", 3, 0);
        end

        // Anything goes
        repeat (3000) begin
            case ($urandom_range(9))
                0: enable <= 1'($urandom);
                1: allowed <= $urandom_range(3) != 0;
                2: stall <= 1'($urandom);
                3: begin
                    clear <= 1;
                    idle();
                    clear <= 0;
                end
                4: begin
                    pop_pct = $urandom_range(100, 1);
                    if (!enable) begin
                        idle(2);
                        fifo_depth = $urandom_range(200, 30);
                        desc_depth = $urandom_range(16, 1);
                    end
                end
                default: words($urandom_range(40, 1), $urandom_range(60));
            endcase
        end

        // rst in the middle of everything
        enable <= 1;
        words(31);
        rst <= 1;
        words(3);
        rst <= 0;
        words(20);
        allowed <= 1;
        settle();

        $display("PASS tb_chunker: %0d payloads, drops: %0d space, %0d descriptor, %0d pending",
                 frames_n, space_drops_n, desc_drops_n, pend_full_n);
        $finish;
    end
    initial #50ms $fatal(1, "timeout");
endmodule
