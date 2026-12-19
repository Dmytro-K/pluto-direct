// SPDX-License-Identifier: BSD-2-Clause
// pd_tx_ingress and pd_gmii_rx_tap against a model that works on whole frames.
//
// GEM side: every cycle is compared with the PHY side 64 clocks earlier; frames the model calls
// "ours" must be blank. FIFO side: the model keeps the offset rules of the contract and the
// expected words, descriptors and counters. The FIFO is either drained all the time or read
// only between frames, so that the model always knows how much room the DUT sees.
`timescale 1ns / 1ps
module tb_tx_ingress;
    import pd_pkg::*;

    localparam int FIFO_WORDS = 32768;
    localparam int DESCS = 1024;
    localparam int DELAY = 64;

    logic clk = 0;
    always #4ns clk = ~clk;

    logic [7:0] phy_rxd = 0, gem_rxd;
    logic phy_rx_dv = 0, phy_rx_er = 0, gem_rx_dv, gem_rx_er;
    logic run = 0, match_en = 0, idle;
    net_cfg_t cfg;
    logic fifo_w_en, desc_w_en;
    logic [63:0] fifo_w_data;
    logic [15:0] fifo_w_level = 0;
    logic [10:0] desc_w_level = 0;
    tx_desc_t desc_w_data;
    tx_in_stats_t stats;

    pd_tx_ingress dut (.*);

    // ---------------------------------------------------------------- model state
    typedef byte unsigned u8;
    u8 f[$];               // current frame: destination MAC .. FCS
    logic f_er[$];
    int pre;               // bytes before the SFD
    longint unsigned m_exp;  // expected offset, bytes
    int m_dgrams, m_gaps, m_late, m_drops, m_bad;
    longint unsigned m_bytes;
    logic [63:0] x_words[$];
    tx_desc_t x_desc[$];
    int x_words_at[$];     // words that must precede each descriptor
    int x_total;
    int got_words, got_desc, desc_words;
    int rd_words_want, rd_desc_want;  // reader between frames
    bit drain = 1;
    int seq;
    int n_ours, n_pass, n_big_gap;

    // ---------------------------------------------------------------- GEM side checker
    typedef struct packed {
        logic       ours;  // set during the whole frame
        logic [4:0] pre;
        logic       men;
        logic       er, dv;
        logic [7:0] d;
    } cyc_t;
    cyc_t hist[DELAY + 1];
    logic tag_ours = 0;
    logic [4:0] tag_pre = 0;
    logic o_dv_prev = 0, o_blank = 0;
    int warm = 0;

    always @(posedge clk) begin
        cyc_t h;
        logic men_early, men_late;
        for (int i = DELAY; i > 0; i--) hist[i] = hist[i-1];
        hist[0] = '{ours: tag_ours, pre: tag_pre, men: match_en, er: phy_rx_er, dv: phy_rx_dv,
                    d: phy_rxd};
        if (warm <= DELAY) warm++;
        else begin
            h = hist[DELAY];
            if (h.dv && !o_dv_prev) begin
                // match_en counts when the destination port is seen; a change right there may
                // go either way, but never in the middle of a frame
                men_early = hist[DELAY - int'(h.pre) - 1 - 37 + 2].men;
                men_late = hist[DELAY - int'(h.pre) - 1 - 37 - 8].men;
                if (h.ours && men_early && men_late) o_blank = 1;
                else if (h.ours && (men_early || men_late)) o_blank = !gem_rx_dv;
                else o_blank = 0;
                if (o_blank) n_ours++;
                else n_pass++;
            end
            if (!h.dv) o_blank = 0;
            if (o_blank ? {gem_rx_er, gem_rx_dv, gem_rxd} != 0
                        : {gem_rx_er, gem_rx_dv, gem_rxd} != {h.er, h.dv, h.d})
                $fatal(1, "%t GEM side: er=%b dv=%b d=%h, expected er=%b dv=%b d=%h blank=%b",
                       $realtime, gem_rx_er, gem_rx_dv, gem_rxd, h.er, h.dv, h.d, o_blank);
            o_dv_prev = h.dv;
        end
    end

    // ---------------------------------------------------------------- FIFO side checker
    int stage_max = 0, queue_max = 0, level_max = 0;
    always @(posedge clk) begin
        int dw, dd;
        dw = 0;
        dd = 0;
        if (desc_w_en) begin
            if (x_desc.size() == 0) $fatal(1, "unexpected descriptor %h", desc_w_data);
            if (desc_w_data != x_desc[0])
                $fatal(1, "%t descriptor %p, expected %p", $realtime, desc_w_data, x_desc[0]);
            if (got_words != x_words_at[0]) $fatal(1, "descriptor before its last word");
            if (desc_w_level >= DESCS) $fatal(1, "descriptor FIFO overflow");
            void'(x_desc.pop_front());
            void'(x_words_at.pop_front());
            got_desc++;
            desc_words = got_words;
            dd++;
        end
        if (fifo_w_en) begin
            if (x_words.size() == 0) $fatal(1, "%t unexpected word", $realtime);
            if (fifo_w_data != x_words[0])
                $fatal(1, "%t word %h, expected %h", $realtime, fifo_w_data, x_words[0]);
            if (fifo_w_level >= FIFO_WORDS) $fatal(1, "data FIFO overflow");
            void'(x_words.pop_front());
            got_words++;
            dw++;
        end
        if (idle && !run && (fifo_w_en || desc_w_en)) $fatal(1, "write while idle");
        if (drain) begin
            if (fifo_w_level != 0) dw--;
            if (desc_w_level != 0) dd--;
        end else begin
            if (rd_words_want != 0) begin
                dw -= rd_words_want;
                rd_words_want = 0;
            end
            if (rd_desc_want != 0) begin
                dd -= rd_desc_want;
                rd_desc_want = 0;
            end
        end
        fifo_w_level <= fifo_w_level + 16'(dw);
        desc_w_level <= desc_w_level + 11'(dd);
        if (int'(fifo_w_level) > level_max) level_max = int'(fifo_w_level);
        if (run && !dut.start) begin
            if (int'(11'(dut.wr_ptr - dut.rd_ptr)) > stage_max)
                stage_max = int'(11'(dut.wr_ptr - dut.rd_ptr));
            if (int'(5'(dut.q_wr - dut.q_rd)) > queue_max)
                queue_max = int'(5'(dut.q_wr - dut.q_rd));
        end
    end

    // ---------------------------------------------------------------- frame generator
    logic [31:0] crc_tab[256];
    function automatic logic [31:0] fcs_of(int n);
        logic [31:0] c;
        c = '1;
        for (int i = 0; i < n; i++) c = crc_tab[8'(c) ^ f[i]] ^ (c >> 8);
        return ~c;
    endfunction

    function automatic void put_fcs();
        logic [31:0] c;
        c = fcs_of(f.size());
        for (int i = 0; i < 4; i++) f.push_back(c[8*i+:8]);
    endfunction

    function automatic void refresh_fcs();
        repeat (4) void'(f.pop_back());
        put_fcs();
    endfunction

    function automatic void put_be(int at, int n, longint unsigned v);
        for (int i = 0; i < n; i++) f[at+i] = u8'(v >> (8 * (n - 1 - i)));
    endfunction
    function automatic longint unsigned get_be(int at, int n);
        longint unsigned v;
        v = 0;
        for (int i = 0; i < n; i++) v = (v << 8) | 64'(f[at+i]);
        return v;
    endfunction
    function automatic void put_le(int at, int n, longint unsigned v);
        for (int i = 0; i < n; i++) f[at+i] = u8'(v >> (8 * i));
    endfunction
    function automatic longint unsigned get_le(int at, int n);
        longint unsigned v;
        v = 0;
        for (int i = n - 1; i >= 0; i--) v = (v << 8) | 64'(f[at+i]);
        return v;
    endfunction

    // A stream frame with `len` bytes of I/Q, `pad` extra bytes and a correct FCS
    function automatic void make_stream(longint unsigned offset, logic [15:0] flags, int len,
                                        int pad);
        f.delete();
        repeat (58) f.push_back(u8'($urandom));
        put_be(0, 6, 64'(cfg.local_mac));
        put_be(12, 2, 64'h0800);
        f[14] = 8'h45;
        put_be(16, 2, 64'(44 + len));
        put_be(20, 2, $urandom_range(1) ? 64'h4000 : 64'h0);
        f[23] = 8'd17;
        put_be(26, 4, 64'(cfg.host_ip));
        put_be(30, 4, 64'(cfg.local_ip));
        put_be(34, 2, 64'(cfg.host_port));
        put_be(36, 2, 64'(cfg.local_port));
        put_be(38, 2, 64'(24 + len));
        put_le(42, 4, 64'(IQNET_TX_MAGIC));
        put_le(46, 4, 64'(seq++));
        put_le(50, 8, {flags, 48'(offset)});
        repeat (len + pad) f.push_back(u8'($urandom));
        put_fcs();
    endfunction

    // Traffic for Linux; some of it looks much like the stream
    function automatic void make_linux();
        int n;
        n = $urandom_range(9) == 0 ? $urandom_range(9018, 64) : $urandom_range(400, 64);
        make_stream(0, 0, n, 0);
        case ($urandom_range(6))
            0: put_be(12, 2, 64'h0806);
            1: put_be(0, 6, 64'hffff_ffff_ffff);
            2: f[23] = 8'd6;
            3: put_be(36, 2, 64'd5001);
            4: put_be(12, 2, 64'h8100);
            5: put_be(26, 4, 64'(cfg.host_ip ^ 32'h1));
            6: while (f.size() > $urandom_range(40, 1)) void'(f.pop_back());  // runt
        endcase
        if (f.size() > 8) refresh_fcs();
    endfunction

    // The rules of the contract, applied to the whole frame
    function automatic bit is_ours();
        return f.size() >= 38 && pre <= 15 && get_be(0, 6) == 64'(cfg.local_mac)
            && get_be(12, 2) == 64'h0800 && f[14] == 8'h45 && (get_be(20, 2) & 64'h3fff) == 0
            && f[23] == 8'd17 && get_be(26, 4) == 64'(cfg.host_ip)
            && get_be(30, 4) == 64'(cfg.local_ip) && get_be(34, 2) == 64'(cfg.host_port)
            && get_be(36, 2) == 64'(cfg.local_port);
    endfunction

    function automatic bit is_good(bit er);
        int udp, len;
        if (er || f.size() < 62) return 0;
        if (get_le(f.size() - 4, 4) != 64'(fcs_of(f.size() - 4))) return 0;
        udp = int'(get_be(38, 2));
        len = udp - 24;
        return get_le(42, 4) == 64'(IQNET_TX_MAGIC) && int'(get_be(16, 2)) == udp + 20
            && len > 0 && len % 24 == 0 && len <= IQNET_MAX_PAYLOAD && f.size() >= 58 + len + 4
            && get_le(50, 6) % 8 == 0;
    endfunction

    function automatic void model(bit er);
        longint unsigned off, gap;
        int words;
        tx_desc_t d;
        if (!is_good(er)) begin
            m_bad++;
            return;
        end
        off = get_le(50, 6);
        words = (int'(get_be(38, 2)) - 24) / 8;
        if (off < m_exp) begin
            m_late++;
            return;
        end
        if (!drain && (int'(x_total) - base_words + words > FIFO_WORDS || m_desc_held >= DESCS))
        begin
            m_drops++;
            return;
        end
        gap = off - m_exp;
        if (gap != 0) m_gaps++;
        if (gap > 64'd16777216) begin
            n_big_gap++;
            gap = 0;
        end
        d.eob = f[56][0];
        d.offset_words = 45'(off / 8);
        d.gap_words = 24'(gap / 8);
        d.len_words = 11'(words);
        for (int i = 0; i < words; i++) x_words.push_back(get_le(58 + 8 * i, 8));
        x_total += words;
        x_desc.push_back(d);
        x_words_at.push_back(x_total);
        m_desc_held++;
        m_dgrams++;
        m_bytes += 64'(words) * 8;
        m_exp = off + 64'(words) * 8;
    endfunction

    int base_words = 0;   // words read while not draining
    int m_desc_held = 0;

    bit modelled = 1;  // 0 at 10/100: nothing is taken

    task automatic send(int gap, int er_at);
        bit ours, er;
        int total;
        ours = is_ours();
        total = pre + 1 + f.size();
        er = er_at >= 0 && er_at < total;
        if (ours && modelled) model(er);
        for (int i = 0; i < total; i++) begin
            @(posedge clk);
            phy_rx_dv <= 1;
            phy_rx_er <= i == er_at;
            phy_rxd   <= i < pre ? 8'h55 : i == pre ? 8'hd5 : f[i-pre-1];
            tag_ours  <= ours;
            tag_pre   <= 5'(pre);
        end
        for (int i = 0; i < gap; i++) begin
            @(posedge clk);
            phy_rx_dv <= 0;
            phy_rx_er <= $urandom_range(19) == 0;  // carrier extension, in-band status
            phy_rxd   <= 8'($urandom);
        end
    endtask

    function automatic int rnd_gap();
        case ($urandom_range(9))
            0: return $urandom_range(200, 12);
            1: return $urandom_range(4, 1);
            2, 3, 4, 5: return 5;
            default: return $urandom_range(14, 5);
        endcase
    endfunction

    function automatic int rnd_len();
        case ($urandom_range(9))
            0: return 8952;
            1, 2: return 1440;
            3, 4, 5: return 24 * $urandom_range(3, 1);
            default: return 24 * $urandom_range(60, 1);
        endcase
    endfunction

    // One random frame of any kind
    task automatic send_random();
        longint unsigned off;
        int len, er_at, n, at;
        logic [15:0] flags;
        bit stale_fcs;
        pre = $urandom_range(29) == 0 ? $urandom_range(20, 8) : $urandom_range(7);
        er_at = -1;
        off = m_exp;
        len = rnd_len();
        flags = $urandom_range(7) == 0 ? 16'h0001 : 16'h0000;
        stale_fcs = 0;
        if ($urandom_range(99) < 25) begin
            make_linux();
            if ($urandom_range(9) == 0) er_at = $urandom_range(f.size() + 8);
            send(rnd_gap(), er_at);
            return;
        end
        // Lost and reordered datagrams
        case ($urandom_range(19))
            0: off = m_exp + 64'(24 * $urandom_range(5000, 1));
            1: off = m_exp >= 64'd240 ? m_exp - 64'(24 * $urandom_range(10, 1)) : m_exp;
            2: off = m_exp + 64'd16777216 + 64'(24 * $urandom_range(2)) - 64'd24;
            3: if ($urandom_range(3) == 0) off = m_exp + 64'($urandom) * 24;
            4: off = m_exp + 64'($urandom_range(7));
            default: ;
        endcase
        make_stream(off, flags, len, $urandom_range(9) == 0 ? $urandom_range(40, 1) : 0);
        case ($urandom_range(19))
            0: begin  // any bit of the frame, stale FCS
                n = $urandom_range(f.size() - 1);
                f[n] ^= u8'(1 << $urandom_range(7));
            end
            1, 2: begin  // any bit of the headers, correct FCS
                f[$urandom_range(57)] ^= u8'(1 << $urandom_range(7));
                refresh_fcs();
            end
            3: begin  // truncated
                n = $urandom_range(f.size() - 1, 1);
                if ($urandom_range(1)) n = f.size() - $urandom_range(9, 1);
                while (f.size() > n) void'(f.pop_back());
                if (f.size() > 4 && $urandom_range(1)) refresh_fcs();
            end
            4: begin  // too long for the buffers, consistent lengths
                make_stream(off, flags, 8952 + 24 * $urandom_range(100, 1), 0);
            end
            5: begin  // lengths that disagree or are not a multiple of 24
                n = int'(get_be(38, 2));
                at = $urandom_range(3) == 0 ? 24 * $urandom_range(3) : $urandom_range(40);
                if ($urandom_range(1)) at = -at;
                if ($urandom_range(2) != 0) put_be(38, 2, 64'(16'(n + at)));
                if ($urandom_range(2) != 0) put_be(16, 2, 64'(16'(n + 20 + at)));
                refresh_fcs();
            end
            6: er_at = $urandom_range(f.size() + pre);
            default: ;
        endcase
        send(rnd_gap(), er_at);
    endtask

    task automatic settle();
        repeat (1300) @(posedge clk);
    endtask

    task automatic check_stats(string what);
        if (x_words.size() != 0 || x_desc.size() != 0)
            $fatal(1, "%s: %0d words and %0d descriptors missing", what, x_words.size(),
                   x_desc.size());
        if (stats.datagrams != 64'(m_dgrams) || stats.bytes != m_bytes || stats.received != m_exp
            || stats.gaps != m_gaps || stats.late != m_late || stats.drops != m_drops
            || stats.bad != m_bad)
            $fatal(1, "%s: %p, expected dgrams %0d bytes %0d received %0d gaps %0d late %0d %s",
                   what, stats, m_dgrams, m_bytes, m_exp, m_gaps, m_late,
                   $sformatf("drops %0d bad %0d", m_drops, m_bad));
        $display("%-14s dgrams %6d gaps %4d late %4d drops %4d bad %4d", what, m_dgrams, m_gaps,
                 m_late, m_drops, m_bad);
    endtask

    task automatic start_run(bit men);
        wait (idle);
        @(posedge clk);
        x_words.delete();
        x_desc.delete();
        x_words_at.delete();
        x_total = 0;
        got_words = 0;
        got_desc = 0;
        desc_words = 0;
        base_words = 0;
        m_desc_held = 0;
        {m_dgrams, m_gaps, m_late, m_drops, m_bad} = '0;
        m_bytes = 0;
        m_exp = 0;
        seq = 0;
        modelled = men;
        run <= 1;
        match_en <= men;
        repeat (3) @(posedge clk);
        if (stats != '0) $fatal(1, "run did not clear the counters");
        repeat (3) @(posedge clk);
    endtask

    task automatic stop_run();
        tx_in_stats_t kept;
        int n;
        @(posedge clk);
        run <= 0;
        match_en <= 0;
        n = 0;
        do begin
            @(posedge clk);
            n++;
        end while (!(idle && !run));
        if (n > 1300) $fatal(1, "idle came after %0d clocks", n);
        @(posedge clk);
        kept = stats;
        if (got_words != desc_words) $fatal(1, "words without a descriptor after a stop");
        if (stats.datagrams != 64'(got_desc)) $fatal(1, "datagrams differ from descriptors");
        repeat (100) @(posedge clk);
        if (stats != kept) $fatal(1, "counters changed after the stop");
    endtask

    // Takes words and descriptors out between frames
    task automatic read_some(int words, int descs);
        settle();
        rd_words_want = words;
        rd_desc_want = descs;
        base_words += words;
        m_desc_held -= descs;
        repeat (4) @(posedge clk);
    endtask

    task automatic use_drain(bit on);
        drain = 1;
        do @(posedge clk); while (fifo_w_level != 0 || desc_w_level != 0);
        drain = on;
        base_words = x_total;
        m_desc_held = 0;
    endtask

    initial begin
        foreach (crc_tab[i]) begin
            crc_tab[i] = 32'(i);
            repeat (8) crc_tab[i] = crc_tab[i][0] ? (crc_tab[i] >> 1) ^ 32'hedb88320
                                                  : crc_tab[i] >> 1;
        end
        cfg.host_mac = 48'h02_11_22_33_44_55;
        cfg.local_mac = 48'h00_0a_35_01_02_03;
        cfg.host_ip = 32'h0a0a0b01;
        cfg.local_ip = 32'h0a0a0b14;
        cfg.host_port = 16'd40123;
        cfg.local_port = 16'd30434;
        repeat (100) @(posedge clk);

        // Not running: everything passes
        modelled = 0;
        repeat (50) send_random();

        // Every bit of every header byte, with a correct FCS
        start_run(1);
        for (int i = 0; i < 58 * 8; i++) begin
            pre = i % 8;
            make_stream(m_exp + 24, 0, 24, 0);
            f[i/8] ^= u8'(1 << (i % 8));
            refresh_fcs();
            send(5, -1);
        end
        settle();
        check_stats("header bits");
        stop_run();
        start_run(1);

        // Frame length around the header and around the end of the payload
        for (int k = 0; k < 480; k++) begin
            int n;
            n = 1 + k / 4;
            pre = $urandom_range(7);
            make_stream(m_exp, 0, 48, 0);
            while (f.size() > n) void'(f.pop_back());
            if (n > 4 && k % 4 == 0) refresh_fcs();
            send(5, -1);
            // the short one must not disturb its neighbour
            pre = 0;
            make_stream(m_exp, 0, 24, 0);
            send($urandom_range(5, 1), -1);
        end
        settle();
        check_stats("truncation");
        stop_run();

        // Line rate: jumbo frames with the shortest gaps, then each followed by tiny ones
        start_run(1);
        for (int i = 0; i < 300; i++) begin
            pre = i < 150 ? 0 : 7;
            make_stream(m_exp, 0, 8952, 0);
            send(5, -1);
            if (i >= 100) repeat (14) begin
                make_stream(m_exp, 0, 24, 0);
                send(5, -1);
            end
        end
        settle();
        check_stats("line rate");
        if (m_drops != 0 || m_bad != 0 || m_gaps != 0) $fatal(1, "line rate: losses");
        stop_run();

        // Everything at once
        for (int k = 0; k < 4; k++) begin
            start_run(1);
            if (k == 2) begin  // offsets beyond 32 bits, up to the top of the 48-bit range
                pre = 7;
                make_stream(64'h0000_7fff_ffff_f000, 0, 1440, 0);
                send(5, -1);
            end
            repeat (4000) send_random();
            settle();
            check_stats("random");
            if (k == 2) begin
                pre = 7;
                make_stream(64'h0000_ffff_ffff_dcf0, 0, 8952, 0);
                send(5, -1);
                make_stream(m_exp, 0, 24, 0);  // ends at 2^48
                send(5, -1);
                make_stream(64'h0000_ffff_ffff_ffe8, 0, 24, 0);  // repeated: late
                send(5, -1);
                make_stream(64'h0, 0, 24, 0);
                send(5, -1);
                settle();
                check_stats("top of range");
            end
            stop_run();
        end

        // Data FIFO full: exact fit, one word too many, recovery with a gap
        start_run(1);
        use_drain(0);
        for (int k = 0; k < 12; k++) begin
            int n;
            repeat (45) begin
                pre = $urandom_range(7);
                make_stream(m_exp, 0, 8952, 0);
                send(5, -1);
            end
            repeat (60) send_random();
            // fill to the last whole 24 bytes
            while (FIFO_WORDS - (x_total - base_words) >= 3) begin
                int room;
                room = (FIFO_WORDS - (x_total - base_words)) / 3;
                pre = 7;
                make_stream(m_exp, 0, 24 * (room > 373 ? 373 : room), 0);
                send(5, -1);
            end
            make_stream(m_exp, 0, 24, 0);
            send(5, -1);
            settle();
            if (int'(fifo_w_level) < FIFO_WORDS - 2) $fatal(1, "FIFO not filled");
            n = $urandom_range(6000, 1);
            read_some(n, $urandom_range(m_desc_held / 2));
            // exact fit after an odd number of words was read
            n = FIFO_WORDS - (x_total - base_words);
            if (n % 3 != 0) read_some(3 - n % 3, 0);
        end
        settle();
        check_stats("data full");
        if (level_max != FIFO_WORDS) $fatal(1, "the FIFO was never filled to the last word");
        if (m_drops == 0) $fatal(1, "no drops");
        use_drain(0);
        // Descriptor FIFO full
        repeat (3) begin
            repeat (1100) begin
                pre = $urandom_range(7);
                make_stream(m_exp, 0, 24, 0);
                send(5, -1);
            end
            settle();
            if (desc_w_level != 11'(DESCS)) $fatal(1, "descriptor FIFO not filled");
            read_some(90, 30);
        end
        repeat (40) begin
            make_stream(m_exp, 0, 24, 0);
            send(5, -1);
        end
        settle();
        check_stats("desc full");
        use_drain(1);
        stop_run();

        // 10/100: run without match_en, the GEM gets everything
        start_run(0);
        repeat (300) send_random();
        settle();
        check_stats("10/100");
        stop_run();

        // run falls at any moment, also inside a frame
        for (int k = 0; k < 400; k++) begin
            bit more;
            start_run(1);
            more = 1;
            fork
                while (more) begin
                    pre = $urandom_range(7);
                    if ($urandom_range(3) == 0) make_linux();
                    else make_stream(m_exp, 0, k % 4 == 0 ? 8952 : 24 * $urandom_range(20, 1), 0);
                    // a bad frame that ends after the stop must not be counted any more
                    send(rnd_gap(), $urandom_range(2) == 0 ? $urandom_range(f.size()) : -1);
                end
                begin
                    repeat ($urandom_range(k % 4 == 0 ? 30000 : 2500, 1)) @(posedge clk);
                    stop_run();
                    more = 0;
                end
            join
        end
        repeat (100) @(posedge clk);

        // and back to normal
        start_run(1);
        repeat (500) send_random();
        settle();
        check_stats("restart");
        stop_run();

        if (n_big_gap == 0) $fatal(1, "no gap above 16 MiB was tried");
        $display("frames taken %0d, passed to the GEM %0d; staging max %0d words, %0d datagrams",
                 n_ours, n_pass, stage_max, queue_max);
        if (stage_max > 1400 || queue_max > 16) $fatal(1, "staging fills up more than expected");
        $display("PASS tb_tx_ingress");
        $finish;
    end
    initial #400ms $fatal(1, "timeout");
endmodule
