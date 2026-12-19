// SPDX-License-Identifier: BSD-2-Clause
// pd_framer: every frame byte by byte against a reference built from the wire format
// document, plus the pending/go handshake, FIFO reads, underrun behaviour and counters.
`timescale 1ns / 1ps
module tb_framer;
    localparam int MIN_IFG = 12;

    typedef byte unsigned bytes_t[$];
    typedef logic [63:0] words_t[$];

    logic clk = 0;
    always #4 clk = ~clk;

    logic             rst = 1;
    pd_pkg::net_cfg_t cfg = '0;
    logic [13:0]      payload_len = 24;
    logic             desc_valid = 0, desc_ready, data_valid = 0, data_ready;
    pd_pkg::rx_desc_t desc_data = '0;
    logic [63:0]      data_data = '0;
    logic             pending, go = 0, tx_en, clear = 0, underrun;
    logic [7:0]       txd;
    logic [63:0]      datagrams, bytes;

    pd_framer dut (.*);

    // ---------------------------------------------------------------- reference model

    function automatic void put_be(ref bytes_t f, input logic [63:0] v, input int n);
        for (int i = n - 1; i >= 0; i--) f.push_back(v[8*i+:8]);
    endfunction

    function automatic void put_le(ref bytes_t f, input logic [63:0] v, input int n);
        for (int i = 0; i < n; i++) f.push_back(v[8*i+:8]);
    endfunction

    // One's-complement sum of bytes [from, to) as big-endian 16-bit words
    function automatic logic [15:0] ref_sum(ref bytes_t f, input int from, input int to,
                                            input logic [15:0] init);
        longint s = longint'(init);
        for (int i = from; i < to; i += 2) s += longint'({f[i], f[i+1]});
        while (s > 65535) s = (s % 65536) + (s / 65536);
        return 16'(s);
    endfunction

    // CRC-32 in the textbook form: polynomial 04C11DB7, most significant bit first
    function automatic logic [31:0] ref_crc(ref bytes_t f, input int from);
        logic [31:0] c = '1, r;
        for (int i = from; i < f.size(); i++)
            for (int b = 0; b < 8; b++)
                c = (c << 1) ^ ((c[31] ^ f[i][b]) ? 32'h04c1_1db7 : 32'h0);
        c = ~c;
        for (int b = 0; b < 32; b++) r[b] = c[31-b];
        return r;
    endfunction

    function automatic bytes_t ref_frame(pd_pkg::net_cfg_t c, logic [31:0] seq,
                                         logic [63:0] offset, words_t pay);
        bytes_t f, ph;
        logic [15:0] s;
        int len = 8 * pay.size();
        repeat (7) f.push_back(8'h55);
        f.push_back(8'hd5);
        put_be(f, 64'(c.host_mac), 6);
        put_be(f, 64'(c.local_mac), 6);
        put_be(f, 64'h0800, 2);
        put_be(f, 64'h4500, 2);
        put_be(f, 64'(20 + 8 + 16 + len), 2);
        put_be(f, 64'(seq[15:0]), 2);
        put_be(f, 64'h4000, 2);
        put_be(f, 64'h4011, 2);
        put_be(f, 64'h0, 2);
        put_be(f, 64'(c.local_ip), 4);
        put_be(f, 64'(c.host_ip), 4);
        s = ~ref_sum(f, 22, 42, 0);
        {f[32], f[33]} = s;
        put_be(f, 64'(c.local_port), 2);
        put_be(f, 64'(c.host_port), 2);
        put_be(f, 64'(8 + 16 + len), 2);
        put_be(f, 64'h0, 2);
        f.push_back("I");
        f.push_back("N");
        f.push_back("Q");
        f.push_back("1");
        put_le(f, 64'(seq), 4);
        put_le(f, offset, 8);
        foreach (pay[i]) put_le(f, pay[i], 8);
        put_be(ph, 64'(c.local_ip), 4);
        put_be(ph, 64'(c.host_ip), 4);
        put_be(ph, 64'h11, 2);
        put_be(ph, 64'(8 + 16 + len), 2);
        s = ~ref_sum(f, 42, f.size(), ref_sum(ph, 0, 12, 0));
        if (s == 0) s = 16'hffff;
        {f[48], f[49]} = s;
        put_le(f, 64'(ref_crc(f, 8)), 4);
        return f;
    endfunction

    function automatic logic [15:0] pay_sum(words_t pay);
        bytes_t b;
        foreach (pay[i]) put_le(b, pay[i], 8);
        return ref_sum(b, 0, b.size(), 0);
    endfunction

    // ---------------------------------------------------------------- FIFOs and arbiter

    pd_pkg::rx_desc_t desc_q[$];
    words_t           data_q;
    bytes_t           want[$];         // expected frames
    int               skip_bad = 0;    // frames that are expected to be damaged
    logic             data_hold = 0;   // the data FIFO pretends to be empty
    int               dropout_pct = 0;
    int               ifg = MIN_IFG;
    logic             go_always = 0;
    logic             abandon = 0;     // the frame in progress was cut by rst

    int     cycle = 0, idle_n = 1000, go_cycle = -1, frames_n = 0, underruns_n = 0;
    int     gap = 0, dropped_n = 0;
    logic   tx_en_q = 0;
    bytes_t rx;

    always @(posedge clk) begin : model
        automatic logic grant;
        cycle <= cycle + 1;
        if (desc_valid && desc_ready) void'(desc_q.pop_front());
        if (data_valid && data_ready) void'(data_q.pop_front());
        desc_valid <= desc_q.size() != 0;
        desc_data  <= desc_q.size() != 0 ? desc_q[0] : '1;
        // Garbage while not valid shows any use of stale data. A dropout must not outlast the
        // 8 cycles of slack that the word buffer gives.
        dropped_n = dropped_n < 4 && $urandom_range(99) < dropout_pct ? dropped_n + 1 : 0;
        if (data_q.size() != 0 && !data_hold && dropped_n == 0) begin
            data_valid <= 1;
            data_data  <= data_q[0];
        end else begin
            data_valid <= 0;
            data_data  <= 64'hdead_beef_dead_beef;
        end

        if (!rst) begin
            if (pending && tx_en) $fatal(1, "pending while a frame is sent");
            if (underrun) underruns_n++;
            if (go && pending) go_cycle = cycle;
            if (tx_en && !tx_en_q) begin
                if (cycle != go_cycle + 1) $fatal(1, "frame starts %0d cycles after go",
                                                  cycle - go_cycle);
                gap = idle_n;
                rx.delete();
            end
            if (tx_en) rx.push_back(txd);
            if (!tx_en && tx_en_q && abandon) begin
                abandon = 0;
            end else if (!tx_en && tx_en_q) begin
                automatic bytes_t w;
                if (want.size() == 0) $fatal(1, "unexpected frame");
                w = want.pop_front();
                if (rx.size() != w.size()) $fatal(1, "frame of %0d bytes, not %0d", rx.size(),
                                                  w.size());
                if (skip_bad != 0) begin
                    skip_bad--;
                    if (rx == w) $fatal(1, "a starved frame cannot be good");
                end else begin
                    foreach (w[i]) if (rx[i] != w[i])
                        $fatal(1, "frame %0d byte %0d: %h, not %h", frames_n, i, rx[i], w[i]);
                end
                frames_n++;
            end
        end
        idle_n  = tx_en ? 0 : idle_n + 1;
        tx_en_q = tx_en;

        // go is registered, like in the arbiter: the gap includes this cycle and the next one
        grant = pending && !go && idle_n + 1 >= ifg;
        go <= go_always || grant;
    end

    // ---------------------------------------------------------------- stimulus

    function automatic words_t random_words(int n);
        words_t w;
        repeat (n) w.push_back({$urandom, $urandom});
        return w;
    endfunction

    task automatic push(logic [31:0] seq, logic [63:0] offset, words_t pay);
        pd_pkg::rx_desc_t d;
        d.seq = seq;
        d.offset = offset;
        d.csum = pay_sum(pay);
        foreach (pay[i]) data_q.push_back(pay[i]);
        desc_q.push_back(d);
        want.push_back(ref_frame(cfg, seq, offset, pay));
    endtask

    task automatic configure(int len);
        cfg = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
        payload_len = 14'(len);
        repeat (3) @(posedge clk);
    endtask

    task automatic drain();
        while (want.size() != 0) @(posedge clk);
        repeat (3) @(posedge clk);
        if (data_q.size() != 0 || desc_q.size() != 0) $fatal(1, "FIFOs are not empty");
    endtask

    task automatic clear_counters();
        clear <= 1;
        @(posedge clk);
        clear <= 0;
        @(posedge clk);
    endtask

    initial begin
        words_t p;
        logic [31:0] seq;
        logic [63:0] offset;
        logic [15:0] s;
        bytes_t f;

        repeat (4) @(posedge clk);
        rst <= 0;

        // Single frames of every kind of length
        foreach (cfg_lens[i]) begin
            configure(cfg_lens[i]);
            clear_counters();
            push($urandom, {$urandom, $urandom}, random_words(cfg_lens[i] / 8));
            drain();
            if (datagrams != 1 || bytes != 64'(cfg_lens[i])) $fatal(1, "counters");
        end

        // The payload makes the UDP sum exactly FFFF: the checksum 0000 is sent as FFFF
        repeat (20) begin
            configure(48);
            seq = $urandom;
            offset = {$urandom, $urandom};
            p = '{0, 0, 0, 0, 0, 0};
            f = ref_frame(cfg, seq, offset, p);
            s = {f[48], f[49]};  // the complement of the sum so far is what is missing
            p[0] = {48'h0, s[7:0], s[15:8]};
            push(seq, offset, p);
            f = want[want.size()-1];
            if ({f[48], f[49]} != 16'hffff) $fatal(1, "the case is not what it should be");
            drain();
        end

        // Both checksums need a second end-around carry: their plain sums end in FFFF. Random
        // frames hit this only once in some thousands.
        repeat (20) begin
            configure(48);
            seq = $urandom;
            offset = {$urandom, $urandom};
            p = '{0, 0, 0, 0, 0, 0};
            cfg.local_ip[15:0] = 16'hffff - 16'(32'h4500 + 92 + seq[15:0] + 32'h4000 + 32'h4011
                                 + cfg.local_ip[31:16] + cfg.host_ip[31:16] + cfg.host_ip[15:0]);
            s = 16'(cfg.local_ip[31:16] + cfg.local_ip[15:0] + cfg.host_ip[31:16]
                    + cfg.host_ip[15:0] + 32'h11 + 2 * 72 + cfg.local_port + cfg.host_port
                    + 32'h494e + 32'h5131);
            for (int k = 0; k < 2; k++) s += {seq[16*k+:8], seq[16*k+8+:8]};
            for (int k = 0; k < 4; k++) s += {offset[16*k+:8], offset[16*k+8+:8]};
            s = 16'hffff - s;
            p[0] = {48'h0, s[7:0], s[15:8]};
            repeat (3) @(posedge clk);
            push(seq, offset, p);
            drain();
        end

        // Short frames back to back, across the wrap of the IPv4 identification: the next frame
        // is ready in time for the minimum gap
        configure(24);
        clear_counters();
        offset = {$urandom, $urandom};
        for (int i = 0; i < 50; i++) begin
            push(32'h1_fff0 + i, offset + 64'(24 * i * (1 + i % 3)), random_words(3));
        end
        while (want.size() != 0) begin
            @(posedge clk);
            if (frames_n > 0 && want.size() < 49 && tx_en && gap != MIN_IFG)
                $fatal(1, "gap of %0d cycles", gap);
        end
        drain();
        if (datagrams != 50 || bytes != 50 * 24) $fatal(1, "counters: %0d %0d", datagrams, bytes);

        // The second payload comes during the first frame, the third long after
        configure(1440);
        push(0, 0, random_words(180));
        repeat (300) @(posedge clk);
        push(1, 1440, random_words(180));
        repeat (5000) @(posedge clk);
        push(2, 2880, random_words(180));
        drain();

        // pending waits for the first data word
        configure(96);
        data_hold = 1;
        @(posedge clk);
        push(5, 7, random_words(12));
        repeat (200) @(posedge clk);
        if (pending) $fatal(1, "pending without data");
        data_hold = 0;
        drain();

        // Dropouts that the word buffer hides
        dropout_pct = 50;
        for (int i = 0; i < 20; i++) push(i, 64'(96 * i), random_words(12));
        drain();
        dropout_pct = 0;
        if (underruns_n != 0) $fatal(1, "%0d underruns", underruns_n);

        // Starved in the middle: that frame is lost, the ones after it are intact
        underruns_n = 0;
        skip_bad = 1;
        push(100, 0, random_words(12));
        push(101, 96, random_words(12));
        push(102, 192, random_words(12));
        wait (tx_en);
        repeat (80) @(posedge clk);
        data_hold = 1;
        repeat (400) @(posedge clk);
        data_hold = 0;
        drain();
        if (underruns_n == 0) $fatal(1, "no underrun");
        underruns_n = 0;

        // go without pending does nothing
        go_always = 1;
        repeat (50) @(posedge clk);
        if (tx_en) $fatal(1, "a frame out of nothing");
        go_always = 0;
        push(7, 0, random_words(12));
        drain();

        // The counters step in the cycle after the last FCS byte; clear wins over a step
        clear_counters();
        for (int k = 0; k < 2; k++) begin
            push(8, 0, random_words(12));
            wait (tx_en);
            repeat (70 + 96 - 1) begin
                @(negedge clk);
                if (datagrams != 64'd0 || bytes != 64'd0) $fatal(1, "counted too early");
            end
            @(negedge clk);
            if (!tx_en) $fatal(1, "frame is too short");
            if (k == 1) clear = 1;
            @(negedge clk);
            clear = 0;
            if (tx_en || datagrams != 64'(k == 0) || bytes != (k == 0 ? 64'd96 : 64'd0))
                $fatal(1, "counters after the last byte");
            drain();
            clear_counters();
        end

        // Reset in the middle of a frame (the FIFO owner starts from empty FIFOs)
        push(9, 0, random_words(12));
        wait (tx_en);
        repeat (90) @(posedge clk);
        abandon = 1;
        rst <= 1;
        repeat (2) @(posedge clk);
        data_q.delete();
        desc_q.delete();
        want.delete();
        repeat (2) @(posedge clk);
        rst <= 0;
        abandon = 0;
        repeat (5) @(posedge clk);
        configure(240);
        for (int i = 0; i < 5; i++) push(i, 64'(240 * i), random_words(30));
        drain();

        // Random lengths, gaps and addresses
        repeat (60) begin
            configure(24 * $urandom_range(40, 1));
            ifg = $urandom_range(40, MIN_IFG);
            dropout_pct = 30 * $urandom_range(1);
            for (int i = 0; i < $urandom_range(6, 1); i++) begin
                push($urandom, {$urandom, $urandom}, random_words(int'(payload_len) / 8));
            end
            drain();
        end
        if (underruns_n != 0) $fatal(1, "%0d underruns", underruns_n);

        $display("PASS tb_framer: %0d frames", frames_n);
        $finish;
    end

    int cfg_lens[8] = '{24, 48, 1440, 1416, 8952, 8928, 240, 24};

    initial #20ms $fatal(1, "timeout");
endmodule
