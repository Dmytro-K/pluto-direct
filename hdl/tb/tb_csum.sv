// SPDX-License-Identifier: BSD-2-Clause
// pd_csum against a byte-wise RFC 1071 sum: random and corner payloads, back to back and with
// gaps, accumulator carries, fixed latency.
`timescale 1ns / 1ps
module tb_csum;
    localparam int LATENCY = 5;
    localparam logic [63:0] ONES = '1;

    typedef logic [63:0] words_t[$];

    logic clk = 0;
    always #4 clk = ~clk;

    logic        valid = 0, clear = 0, last = 0, sum_valid;
    logic [63:0] data = 0;
    logic [15:0] sum;
    pd_csum dut (.*);

    // Wire bytes, big-endian 16-bit words, end-around carry at every step
    function automatic logic [15:0] ref_sum(words_t w);
        logic [16:0] s = 0;
        byte unsigned b[$];
        foreach (w[i]) for (int k = 0; k < 8; k++) b.push_back(w[i][8*k+:8]);
        for (int i = 0; i < b.size(); i += 2) begin
            s = {1'b0, s[15:0]} + {1'b0, b[i], b[i+1]};
            if (s[16]) s = {1'b0, s[15:0]} + 17'd1;
        end
        return s[15:0];
    endfunction

    int          cycle = 0;
    logic [15:0] want_sum[$];
    int          want_cycle[$];
    int          checked = 0;

    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (last) want_cycle.push_back(cycle + LATENCY);
        // The pipeline has no reset and starts with garbage
        if (sum_valid && cycle >= LATENCY) begin
            if (want_sum.size() == 0) $fatal(1, "unexpected sum_valid");
            if (sum != want_sum[0]) $fatal(1, "sum %h, expected %h", sum, want_sum[0]);
            if (cycle != want_cycle[0]) $fatal(1, "latency off by %0d", cycle - want_cycle[0]);
            void'(want_sum.pop_front());
            void'(want_cycle.pop_front());
            checked++;
        end
    end

    task automatic idle_cycle();
        valid <= 0;
        clear <= 0;
        last  <= 0;
        data  <= {$urandom, $urandom};
        @(posedge clk);
    endtask

    task automatic send(words_t w, int gap_pct = 0);
        foreach (w[i]) begin
            while ($urandom_range(99) < gap_pct) idle_cycle();
            valid <= 1;
            clear <= i == 0;
            last  <= i == w.size() - 1;
            data  <= w[i];
            if (i == w.size() - 1) want_sum.push_back(ref_sum(w));
            @(posedge clk);
        end
    endtask

    function automatic words_t random_words(int n, logic [63:0] or_mask = 0);
        words_t w;
        repeat (n) w.push_back({$urandom, $urandom} | or_mask);
        return w;
    endfunction

    function automatic words_t repeated(int n, logic [63:0] a, logic [63:0] b);
        words_t w;
        repeat (n) begin
            w.push_back(a);
            w.push_back(b);
        end
        return w;
    endfunction

    initial begin
        words_t w;
        // The reference itself: example of RFC 1071, section 3
        w = '{64'hf7f6_f5f4_03f2_0100};
        if (ref_sum(w) != 16'hddf2) $fatal(1, "reference: %h", ref_sum(w));

        repeat (10) idle_cycle();
        w = '{64'h0};                                        send(w);
        w = '{ONES};                                         send(w);
        w = '{64'h1, 64'h0, 64'h0, ONES};                    send(w);
        w = '{64'h0000_ffff_0000_ffff, 64'h0000_0000_0000_0100}; send(w);
        send(repeated(90, ONES, ONES));
        send(repeated(4, 0, 0));
        send(repeated(17, 64'hffff_ffff_ffff_fffe, 64'hffff_ffff_ffff_fffe));
        send(repeated(50, 64'h0100_0000_0000_0000, 64'h0000_0000_0000_ffff));
        send(repeated(1, 64'hff00_ff00_ff00_ff00, 64'h00ff_00ff_00ff_00ff));
        for (int i = 1; i < 5; i++) send(random_words(i));
        send(random_words(180));
        send(random_words(1119));
        for (int i = 0; i < 300; i++) send(random_words($urandom_range(12, 1)));
        for (int i = 0; i < 100; i++) send(random_words($urandom_range(60, 1)), 40);
        // 16384 words of ones already reach 2**32
        send(repeated(20000, ONES, ONES));
        send(random_words(40000, 64'hfff0_fff0_fff0_fff0));
        w = '{ONES};
        send(w);
        // The last word is the one that carries out of the 32-bit accumulator (0001_0002_FFFC),
        // and a sum with bit 31 set
        w.delete();
        repeat (16385) w.push_back(ONES);
        send(w);
        w = w[0:9999];
        send(w);

        // clear without valid forgets what was summed before it
        valid <= 1; clear <= 0; last <= 0; data <= 64'h1234;
        @(posedge clk);
        valid <= 0; clear <= 1; data <= ONES;
        @(posedge clk);
        clear <= 0; last <= 1;
        want_sum.push_back(0);
        @(posedge clk);
        repeat (LATENCY + 3) idle_cycle();

        if (want_sum.size() != 0 || checked < 417) $fatal(1, "%0d sums checked", checked);
        $display("PASS tb_csum: %0d sums", checked);
        $finish;
    end
    initial #10ms $fatal(1, "timeout");
endmodule
