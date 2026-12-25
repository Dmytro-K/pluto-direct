// SPDX-License-Identifier: BSD-2-Clause
// pd_rx_stream with three unrelated clocks, live data and a behavioural arbiter. Every frame on
// the wire is compared byte by byte with a reference; the input words carry their own index, so
// the checker also knows which input words a frame must hold and whether any of them is stale.
`timescale 1ns / 1ps
module tb_rx_stream;
    localparam int MIN_IFG = 12;
    localparam int FIFO_DEPTH = 4096;

    typedef byte unsigned bytes_t[$];
    typedef logic [63:0] words_t[$];

    // ---------------------------------------------------------------- clocks

    localparam realtime SMP_61M44 = 8.138ns;  // half periods
    localparam realtime GTX_1G = 4.0ns;

    logic    axi_clk = 0, smp_clk = 0, gtx_clk = 0;
    realtime smp_half = SMP_61M44, gtx_half = GTX_1G;
    logic    smp_run = 1, gtx_run = 1;
    always #5ns axi_clk = ~axi_clk;
    initial #1.7ns forever #(smp_half) if (smp_run || smp_clk) smp_clk = ~smp_clk;
    initial #0.9ns forever #(gtx_half) if (gtx_run || gtx_clk) gtx_clk = ~gtx_clk;

    // ---------------------------------------------------------------- device under test

    logic             axi_rst = 1, smp_rst = 1, gtx_rst = 1;
    logic             enable = 0, link_up = 1, clear = 0, snapshot = 0;
    pd_pkg::net_cfg_t cfg = '0;
    logic [13:0]      payload_len = 1440;
    logic [1:0]       speed_mode = 2'b10;
    logic             armed, streaming, snapshot_done;
    logic [63:0]      datagrams, bytes, overflows, linux_frames, linux_drops;
    logic [31:0]      fifo_hwm;
    logic             s_valid = 0;
    logic [63:0]      s_data = 0;
    logic             smp_gate;
    logic             pending, allowed, go = 0, tx_en, arb_clear;
    logic [7:0]       txd;
    logic [63:0]      arb_linux_frames = 0, arb_linux_drops = 0;

    logic    chunk_run;
    pd_rx_stream #(.FIFO_DEPTH(FIFO_DEPTH), .DESC_DEPTH(16)) dut (.*);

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

    // ---------------------------------------------------------------- data source

    int feed_left = 0;     // words still to send, -1: for ever
    int feed_pct = 100;
    int feed_idx = 0;      // index of the next word

    function automatic logic [63:0] word_of(int i);
        return {32'(i) * 32'h9e37_79b1 ^ 32'h5a5a_1234, 32'(i)};
    endfunction

    always @(posedge smp_clk) begin
        if (feed_left != 0 && $urandom_range(99) < feed_pct) begin
            s_valid  <= 1;
            s_data   <= word_of(feed_idx);
            feed_idx <= feed_idx + 1;
            if (feed_left > 0) feed_left <= feed_left - 1;
        end else begin
            s_valid <= 0;
            s_data  <= {$urandom, $urandom};
        end
    end

    // The gate follows enable through two registers and nothing else
    logic en_q1 = 0, en_q2 = 0;
    always @(posedge smp_clk) begin
        en_q1 <= enable;
        en_q2 <= en_q1;
        if ($time > 200 && smp_gate !== en_q2) $fatal(1, "smp_gate %b, not %b", smp_gate, en_q2);
    end

    // ---------------------------------------------------------------- arbiter

    logic line_busy = 0;   // Linux occupies the line
    logic linux_tick = 0;  // Linux frames pass all the time
    int   idle_n = 100;

    always @(posedge gtx_clk) begin
        go <= 0;
        idle_n = (tx_en || go) ? 0 : idle_n + 1;
        if (pending && allowed && !go && !line_busy && idle_n >= MIN_IFG - 2) go <= 1;
        // Both counters step together, so a torn snapshot shows
        if (linux_tick) begin
            arb_linux_frames <= arb_linux_frames + 1;
            arb_linux_drops  <= arb_linux_drops + 1;
        end
        if (arb_clear || gtx_rst) begin
            arb_linux_frames <= 0;
            arb_linux_drops  <= 0;
        end
    end

    // ---------------------------------------------------------------- frame checker

    bytes_t      rx;
    logic        tx_en_q = 0;
    logic        cut = 0;          // a reset of gtx may truncate a frame
    int          frames_n = 0;     // all frames, and those of the current stream
    int          stream_n = 0;
    int          streams_n = 0;
    int          gaps_n = 0;       // payloads missing between frames
    logic [63:0] last_offset = 0;
    int          base = 0;         // input index of stream offset 0
    int          min_base = 0;     // words before this one are stale
    realtime     fresh_from = 0;   // frames that start after this must be fresh
    realtime     t_start = 0;

    function automatic void check_frame();
        logic [31:0] seq, k;
        logic [63:0] offset;
        words_t      pay;
        bytes_t      w;
        int          pw = int'(payload_len) / 8;
        if (rx.size() != 70 + int'(payload_len)) $fatal(1, "frame of %0d bytes", rx.size());
        for (int i = 0; i < 4; i++) seq[8*i+:8] = rx[54+i];
        for (int i = 0; i < 8; i++) offset[8*i+:8] = rx[58+i];
        for (int i = 0; i < 4; i++) k[8*i+:8] = rx[66+i];
        for (int i = 0; i < pw; i++) pay.push_back(word_of(int'(k) + i));
        w = ref_frame(cfg, seq, offset, pay);
        foreach (w[i]) if (rx[i] != w[i])
            $fatal(1, "seq %0d byte %0d: %h, not %h", seq, i, rx[i], w[i]);

        if (offset % 64'(payload_len) != 0) $fatal(1, "offset %0d", offset);
        if (seq == 0) begin
            base = int'(k) - int'(offset / 8);
            stream_n = 0;
            gaps_n = int'(offset / 64'(payload_len));
            streams_n++;
        end else begin
            if (seq != 32'(stream_n)) $fatal(1, "seq %0d, not %0d", seq, stream_n);
            if (offset <= last_offset) $fatal(1, "offset goes back");
            gaps_n += int'((offset - last_offset) / 64'(payload_len)) - 1;
            if (int'(k) != base + int'(offset / 8))
                $fatal(1, "offset %0d does not belong to word %0d", offset, k);
        end
        if (t_start > fresh_from && base < min_base)
            $fatal(1, "stale data: stream of word %0d, restarted at %0d", base, min_base);
        last_offset = offset;
        stream_n++;
        frames_n++;
    endfunction

    logic up = 0;                  // the first reset is over
    always @(posedge gtx_clk) if (up) begin
        if (tx_en) begin
            if (!tx_en_q) begin
                rx.delete();
                t_start = $realtime;
            end
            rx.push_back(txd);
        end else if (tx_en_q) begin
            if (cut) cut = 0;
            else check_frame();
        end
        tx_en_q = tx_en;
    end

    // ---------------------------------------------------------------- control

    // Which states the two machines were in when enable changed
    logic [3:0] a_fall = 0, a_rise = 0;
    logic [4:0] g_fall = 0, g_rise = 0;

    task automatic set_enable(logic v);
        @(posedge axi_clk);
        if (v && !enable) begin
            min_base = feed_idx;
            fresh_from = $realtime + 12 * 2 * gtx_half;
            a_rise[dut.a_state] = 1;
            g_rise[dut.g_state] = 1;
        end
        if (!v && enable) begin
            a_fall[dut.a_state] = 1;
            g_fall[dut.g_state] = 1;
        end
        enable <= v;
        @(posedge axi_clk);
    endtask

    // The default covers the drain of a full FIFO at 25 MHz
    task automatic wait_armed(logic v, realtime limit = 200us);
        realtime t0 = $realtime;
        repeat (3) @(posedge axi_clk);
        while (armed !== v) begin
            @(posedge axi_clk);
            if ($realtime - t0 > limit)
                $fatal(1, "armed is not %b: smp state %0d, gtx state %0d", v, dut.a_state,
                       dut.g_state);
        end
    endtask

    task automatic start(int len);
        cfg = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
        payload_len <= 14'(len);
        set_enable(1);
        wait_armed(1);
    endtask

    task automatic stop();
        set_enable(0);
        wait_armed(0);
        if (tx_en) $fatal(1, "a frame after armed has fallen");
    endtask

    task automatic pulse(logic do_clear, logic do_snapshot);
        @(posedge axi_clk);
        clear    <= do_clear;
        snapshot <= do_snapshot;
        @(posedge axi_clk);
        clear    <= 0;
        snapshot <= 0;
        @(posedge axi_clk);
        if (do_snapshot && snapshot_done) $fatal(1, "snapshot_done is stale");
    endtask

    task automatic wait_snapshot(realtime limit = 10us);
        realtime t0 = $realtime;
        while (!snapshot_done) begin
            @(posedge axi_clk);
            if ($realtime - t0 > limit) $fatal(1, "no snapshot");
        end
    endtask

    task automatic take_snapshot(logic with_clear = 0);
        pulse(with_clear, 1);
        wait_snapshot();
        if (bytes != datagrams * 64'(payload_len)) $fatal(1, "torn snapshot: %0d datagrams, %0d",
                                                          datagrams, bytes);
        if (linux_frames != linux_drops) $fatal(1, "torn snapshot: Linux counters");
        if (fifo_hwm > FIFO_DEPTH) $fatal(1, "fifo_hwm %0d", fifo_hwm);
    endtask

    task automatic expect_counters(string what, longint dg, longint ovf);
        take_snapshot();
        if (datagrams != 64'(dg) || overflows != 64'(ovf))
            $fatal(1, "%s: %0d datagrams, %0d overflows; expected %0d and %0d", what, datagrams,
                   overflows, dg, ovf);
    endtask

    // n payloads (or some more words), then silence until everything is on the wire
    task automatic feed(int words, int pct = 100);
        feed_pct = pct;
        @(negedge smp_clk);
        feed_left = words;
        while (feed_left != 0) @(posedge smp_clk);
        repeat (30) @(posedge smp_clk);
    endtask

    task automatic flush();
        int quiet = 0;
        while (quiet < 200) begin
            @(posedge gtx_clk);
            quiet = (tx_en || pending) ? 0 : quiet + 1;
        end
    endtask

    task automatic wait_frames(int n, realtime limit = 2ms);
        int      f = frames_n;
        realtime t0 = $realtime;
        while (frames_n < f + n) begin
            @(posedge gtx_clk);
            if ($realtime - t0 > limit) $fatal(1, "only %0d of %0d frames", frames_n - f, n);
        end
    endtask

    task automatic set_smp(logic on);
        smp_run = on;
        if (!on) #(3 * smp_half);
    endtask

    task automatic set_gtx(logic on);
        gtx_run = on;
        if (!on) #(3 * gtx_half);
        fresh_from = $realtime + 12 * 2 * gtx_half;
    endtask

    // The streamer must come back from whatever happened before, with a clean stream, and stop
    task automatic check_alive();
        smp_run = 1;
        set_gtx(1);
        link_up <= 1;
        line_busy = 0;
        feed_left = -1;
        if (!enable) set_enable(1);
        wait_armed(1);
        #1us;
        if (!armed) $fatal(1, "armed does not stay");
        wait_frames(3);
        if (!armed || !streaming) $fatal(1, "not streaming");
        stop();
    endtask

    // ---------------------------------------------------------------- scenarios

    task automatic test_basic();
        longint d;
        start(240);
        if (!streaming) $fatal(1, "not streaming");
        feed(6 * 30, 12);
        flush();
        linux_tick = 1;
        repeat (5) @(posedge gtx_clk);
        linux_tick = 0;
        repeat (5) @(posedge gtx_clk);
        expect_counters("basic", 6, 0);
        d = longint'(linux_frames);
        if (d < 4 || d > 6) $fatal(1, "linux_frames %0d", d);
        if (stream_n != 6 || last_offset != 5 * 240) $fatal(1, "wrong frames");
        stop();
        // Counters survive the stop, and a Linux frame does not change them any more
        linux_tick = 1;
        repeat (20) @(posedge gtx_clk);
        linux_tick = 0;
        expect_counters("frozen", 6, 0);
        if (linux_frames != 64'(d)) $fatal(1, "linux_frames is not frozen");
        // Nothing of the input gets through while disabled
        feed(300);
        flush();
        // The next start counts from zero
        start(240);
        take_snapshot();
        if (datagrams != 0 || overflows != 0 || linux_frames != 0 || fifo_hwm != 0)
            $fatal(1, "counters after a start");
        stop();
    endtask

    task automatic test_jumbo();
        start(8952);
        feed(3 * 1119, 25);
        flush();
        expect_counters("jumbo", 3, 0);
        stop();
        // 2-channel CS12 limit, more than the line can take: whole payloads are lost
        start(8928);
        feed(40 * 1116);
        flush();
        take_snapshot();
        if (overflows == 0 || datagrams + overflows != 40) $fatal(1, "jumbo overflow");
        if (datagrams != 64'(stream_n) || overflows < 64'(gaps_n)) $fatal(1, "jumbo counters");
        stop();
    endtask

    task automatic test_overflow();
        static int lens[4] = '{24, 72, 1440, 4800};
        foreach (lens[i]) begin
            int n = 120000 / lens[i] * 2;
            start(lens[i]);
            feed(n * lens[i] / 8);
            flush();
            take_snapshot();
            if (datagrams + overflows != 64'(n)) $fatal(1, "payloads do not add up");
            if (datagrams != 64'(stream_n)) $fatal(1, "datagrams");
            if (overflows == 0 || gaps_n == 0) $fatal(1, "no overflow");
            // One more payload after the jam: its frame shows all the drops before it
            feed(lens[i] / 8);
            flush();
            expect_counters("after the jam", stream_n, longint'(gaps_n));
            if (last_offset != 64'(n) * 64'(lens[i])) $fatal(1, "last offset");
            stop();
        end
    endtask

    task automatic test_hwm();
        start(1440);
        line_busy = 1;
        feed(10 * 180);
        // The read side has taken at most its four words of look-ahead
        take_snapshot();
        if (fifo_hwm < 1800 - 4 || fifo_hwm > 1800 || datagrams != 0)
            $fatal(1, "fifo_hwm %0d", fifo_hwm);
        feed(20 * 180);
        line_busy = 0;
        flush();
        expect_counters("jam", 22, 8);
        // clear: alone, and together with the snapshot
        pulse(1, 0);
        expect_counters("clear", 0, 0);
        if (fifo_hwm != 0) $fatal(1, "fifo_hwm after clear");
        feed(2 * 180);
        flush();
        linux_tick = 1;
        #1us;
        repeat (20) begin
            pulse(1, 1);
            wait_snapshot();
            // The snapshot is taken a few cycles after the clear
            if (datagrams != 0 || bytes != 0 || overflows != 0 || linux_frames > 20)
                $fatal(1, "snapshot with clear");
        end
        linux_tick = 0;
        feed(180);
        flush();
        stop();
        expect_counters("stopped", 1, 0);
        pulse(1, 0);
        expect_counters("clear while stopped", 0, 0);
    endtask

    task automatic test_link();
        link_up <= 0;
        start(240);
        if (streaming) $fatal(1, "streaming without a link");
        feed(3 * 30);
        link_up <= 1;
        repeat (10) @(posedge axi_clk);
        if (!streaming) $fatal(1, "not streaming");
        feed(3 * 30);
        flush();
        expect_counters("link", 3, 3);
        if (last_offset != 5 * 240 || gaps_n != 3) $fatal(1, "link: wrong payloads");
        // Link lost and back in the middle of payloads under load
        feed_pct = 10;
        feed_left = -1;
        repeat (40) begin
            #($urandom_range(3000) * 1ns) link_up <= ~link_up;
        end
        link_up <= 1;
        wait_frames(3);
        feed_left = 0;
        stop();
    endtask

    task automatic test_speed();
        static realtime half[3] = '{20ns, 200ns, GTX_1G};
        static logic [1:0] mode[3] = '{2'b01, 2'b00, 2'b10};
        for (int i = 0; i < 3; i++) begin
            int f = frames_n;
            gtx_half = half[i];
            speed_mode = mode[i];
            #2us;
            repeat (2) begin
                cfg = '1;
                payload_len <= 240;
                feed_left = 0;
                #1us;
                set_enable(1);
                wait_armed(1, 10us);
                if (streaming != (i == 2)) $fatal(1, "streaming at speed %b", mode[i]);
                feed(5 * 30);
                if (i != 2) begin
                    #20us;
                    expect_counters("slow link", 0, 5);
                    if (frames_n != f) $fatal(1, "a frame at 10/100");
                end else begin
                    flush();
                    expect_counters("1G", 5, 0);
                end
                set_enable(0);
                wait_armed(0, 10us);
            end
        end
        // The speed changes during the stream
        start(240);
        feed_pct = 20;
        feed_left = -1;
        wait_frames(3);
        speed_mode = 2'b01;
        gtx_half = 20ns;
        #100us;
        if (!armed || streaming || allowed) $fatal(1, "stream at 100M");
        gtx_half = GTX_1G;
        speed_mode = 2'b10;
        wait_frames(10);
        take_snapshot();
        if (overflows == 0) $fatal(1, "no drops at 100M");
        stop();
        feed_left = 0;
    endtask

    // Stop and restart with all kinds of leftovers: a half-written payload, a full descriptor
    // FIFO with more descriptors inside the chunker, a frame on the wire
    task automatic test_leftovers();
        for (int i = 0; i < 6; i++) begin
            smp_half = i % 2 ? 120ns : SMP_61M44;
            start(240);
            feed(2 * 30 + 15);
            flush();
            expect_counters("half a payload", 2, 0);
            stop();
            start(240);
            feed(3 * 30);
            flush();
            expect_counters("after half a payload", 3, 0);
            stop();

            start(24);
            line_busy = 1;
            feed(90);
            take_snapshot();
            if (overflows == 0 || datagrams != 0) $fatal(1, "descriptor FIFO is not full");
            stop();
            line_busy = 0;
            start(24);
            feed(9);
            flush();
            expect_counters("after a full queue", 3, 0);
            stop();

            // The running frame is finished before armed falls
            start(1440);
            feed_pct = 100;
            feed_left = -1;
            wait (tx_en);
            #($urandom_range(5000) * 1ns);
            begin
                int f = frames_n;
                logic busy = tx_en;
                stop();
                repeat (2) @(posedge gtx_clk);
                if (frames_n < f + int'(busy)) $fatal(1, "the last frame is missing");
            end
            #20us;
            if (tx_en || pending) $fatal(1, "activity after the stop");
            feed_left = 0;
        end
        smp_half = SMP_61M44;
    endtask

    // enable falls d ns after a start and comes back e ns later, for every d of the handshake
    // and with different clock ratios
    task automatic test_abort();
        static realtime smp[4] = '{SMP_61M44, 16.3ns, 70ns, 8.138ns};
        static realtime gtx[4] = '{GTX_1G, GTX_1G, GTX_1G, 20ns};
        static int      low[4] = '{60, 130, 500, 2000};
        feed_pct = 60;
        feed_left = -1;
        for (int c = 0; c < 4; c++) begin
            smp_half = smp[c];
            gtx_half = gtx[c];
            for (int d = 0; d < 1500; d += 10) begin
                set_enable(1);
                #(d * 1ns);
                set_enable(0);
                if (d % 3 == 0) begin
                    wait_armed(0);
                end else begin
                    // Long enough for at least one of the domains to see it
                    #(low[(d / 10) % 4] * 1ns);
                end
                if (d % 50 == 0) check_alive();
            end
            check_alive();
        end
        smp_half = SMP_61M44;
        gtx_half = GTX_1G;
        feed_left = 0;
    endtask

    // A clock stops d ns after enable has changed; enable toggles meanwhile
    task automatic test_clock_stop();
        feed_pct = 30;
        feed_left = -1;
        payload_len <= 240;
        for (int which = 0; which < 2; which++) begin
            for (int kind = 0; kind < 4; kind++) begin
                for (int d = 0; d < 700; d += 9) begin
                    set_enable(1);
                    if (kind >= 2) begin
                        wait_armed(1);
                        #($urandom_range(5000) * 1ns);
                        set_enable(0);
                    end
                    #(d * 1ns);
                    if (which == 0) set_smp(0);
                    else set_gtx(0);
                    case (kind)
                        0: begin  // 1 -> 0 while stopped
                            set_enable(0);
                            #500ns;
                        end
                        1: begin  // 1 -> 0 -> 1
                            set_enable(0);
                            #500ns;
                            set_enable(1);
                            #500ns;
                        end
                        2: begin  // 0 -> 1
                            set_enable(1);
                            #500ns;
                        end
                        default: begin  // 0 -> 1 -> 0
                            set_enable(1);
                            #500ns;
                            set_enable(0);
                            #500ns;
                        end
                    endcase
                    if (which == 0) set_smp(1);
                    else set_gtx(1);
                    wait_armed(enable);
                    if (enable) wait_frames(1);
                    check_alive();
                end
            end
        end
        feed_left = 0;

        // The gtx clock misses a stop and comes back together with enable, while the sample clock
        // is too slow to say in time that this is a new stream: nothing of the old one may go out
        smp_half = 120ns;
        for (int d = 0; d < 1000; d += 100) begin
            start(240);
            line_busy = 1;
            feed(4 * 30);
            if (!pending) $fatal(1, "no frame is waiting");
            set_gtx(0);
            set_enable(0);
            #2us;
            set_enable(1);
            #(d * 1ns);
            set_gtx(1);
            #150ns line_busy = 0;
            feed_left = -1;
            wait_armed(1);
            wait_frames(3);
            check_alive();
            feed_left = 0;
        end
        smp_half = SMP_61M44;

        // enable falls and rises within one frame while the sample clock stands still: only the
        // gtx side can see it, and it must not forget it before the frame ends
        repeat (10) begin
            start(1440);
            feed(3 * 180);
            wait (tx_en);
            set_smp(0);
            set_enable(0);
            #100ns;
            set_enable(1);
            #50ns;
            if (armed) $fatal(1, "armed still shows the old stream");
            if (!tx_en) $fatal(1, "the frame is over too early");
            #30us;
            check_alive();
            feed_left = 0;
        end
    endtask

    // The sample clock stops and changes its rate in the middle of a stream (sample rate change)
    task automatic test_rate_change();
        int f;
        start(240);
        feed_pct = 12;
        feed_left = 40 * 30;
        repeat (4) begin
            #($urandom_range(6000, 2000) * 1ns);
            set_smp(0);
            f = frames_n;
            #30us;
            if (frames_n - f > 4) $fatal(1, "frames without a clock");
            if (!armed || !streaming) $fatal(1, "armed must not depend on the data clock");
            smp_half = $urandom_range(40, 8) * 1ns;
            set_smp(1);
        end
        smp_half = SMP_61M44;
        while (feed_left != 0) @(posedge smp_clk);
        repeat (30) @(posedge smp_clk);
        flush();
        expect_counters("rate change", 40, 0);
        if (stream_n != 40 || gaps_n != 0) $fatal(1, "the stream was interrupted");
        stop();
    endtask

    task automatic test_snapshot();
        logic [63:0] d, o;
        start(72);
        linux_tick = 1;
        feed_pct = 100;
        feed_left = -1;
        d = 0;
        o = 0;
        repeat (500) begin
            #($urandom_range(400) * 1ns);
            take_snapshot();
            if (datagrams < d || overflows < o) $fatal(1, "counters go back");
            d = datagrams;
            o = overflows;
            repeat ($urandom_range(40)) begin
                @(posedge axi_clk);
                if (datagrams != d || overflows != o) $fatal(1, "the snapshot changes");
            end
        end
        if (d < 100 || o < 100) $fatal(1, "nothing to measure");

        // A stopped clock holds the snapshot back, and a second request does not fool it
        for (int which = 0; which < 2; which++) begin
            if (which == 0) set_smp(0);
            else set_gtx(0);
            repeat (3) begin
                pulse(0, 1);
                #5us;
                if (snapshot_done) $fatal(1, "snapshot without a clock");
            end
            if (which == 0) set_smp(1);
            else set_gtx(1);
            wait_snapshot();
            if (datagrams < d || overflows < o) $fatal(1, "old snapshot");
            take_snapshot();
        end
        linux_tick = 0;
        stop();
        feed_left = 0;
    endtask

    task automatic test_resets();
        feed_pct = 50;
        feed_left = -1;
        payload_len <= 240;
        for (int i = 0; i < 60; i++) begin
            set_enable(1);
            if (i % 2) wait_armed(1);
            #($urandom_range(i % 2 ? 5000 : 500) * 1ns);
            if (i % 4 < 2) begin
                @(posedge smp_clk) smp_rst <= 1;
                repeat (16) @(posedge smp_clk);
                // The gtx side goes on until it sees the request for a restart
                min_base = feed_idx;
                fresh_from = $realtime + 150ns;
                smp_rst <= 0;
            end else begin
                @(posedge gtx_clk) gtx_rst <= 1;
                cut = 1;
                repeat (16) @(posedge gtx_clk);
                cut = 0;
                gtx_rst <= 0;
            end
            // Back without any help from outside
            #200ns;
            wait_armed(1);
            wait_frames(2);
            check_alive();
        end
        feed_left = 0;

        // axi_rst while a snapshot waits for a stopped clock: the next one must wait as well
        start(240);
        feed(90);
        flush();
        take_snapshot();
        set_gtx(0);
        pulse(0, 1);
        #1us;
        @(posedge axi_clk) axi_rst <= 1;
        repeat (4) @(posedge axi_clk);
        axi_rst <= 0;
        pulse(1, 1);
        #5us;
        if (snapshot_done) $fatal(1, "snapshot without a clock after axi_rst");
        set_gtx(1);
        wait_snapshot();
        expect_counters("after axi_rst", 0, 0);
        stop();
    endtask

    task automatic test_random();
        feed_left = -1;
        for (int i = 0; i < 150; i++) begin
            payload_len <= 14'(24 * $urandom_range(80, 1));
            cfg = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
            smp_half = $urandom_range(60, 8) * 1ns + 0.138ns;
            feed_pct = $urandom_range(100, 10);
            #500ns;
            repeat ($urandom_range(25, 5)) begin
                case ($urandom_range(7))
                    0, 1: begin
                        set_enable(~enable);
                        #500ns;  // seen by every running clock
                    end
                    2: link_up <= 1'($urandom);
                    3: line_busy = 1'($urandom);
                    4: pulse(1'($urandom), 1'($urandom));
                    5: if (gtx_run) set_smp(~smp_run);
                    6: if (smp_run) set_gtx(~gtx_run);
                    default: #($urandom_range(20000) * 1ns);
                endcase
                #($urandom_range(1500) * 1ns);
            end
            check_alive();
        end
        smp_half = SMP_61M44;
        feed_left = 0;
    endtask

    initial begin
        #150ns;
        @(posedge axi_clk) axi_rst <= 0;
        @(posedge smp_clk) smp_rst <= 0;
        @(posedge gtx_clk) gtx_rst <= 0;
        #200ns;
        up = 1;
        if (armed || streaming || snapshot_done || tx_en) $fatal(1, "not idle after the reset");

        test_basic();        $display("  basic");
        test_jumbo();        $display("  jumbo");
        test_overflow();     $display("  overflow");
        test_hwm();          $display("  hwm, clear");
        test_link();         $display("  link");
        test_speed();        $display("  speed");
        test_leftovers();    $display("  leftovers");
        test_abort();        $display("  abort");
        test_clock_stop();   $display("  clock stop");
        test_rate_change();  $display("  rate change");
        test_snapshot();     $display("  snapshot");
        test_resets();       $display("  resets");
        test_random();       $display("  random");

        // enable has changed in every state of both machines
        if (a_fall != '1 || g_fall != '1 || a_rise != '1 || g_rise != '1)
            $fatal(1, "states without an enable change: %b %b %b %b", a_fall, g_fall, a_rise,
                   g_rise);
        $display("PASS tb_rx_stream: %0d frames in %0d streams", frames_n, streams_n);
        $finish;
    end
    initial #500ms $fatal(1, "timeout");
endmodule
