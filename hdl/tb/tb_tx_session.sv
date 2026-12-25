// SPDX-License-Identifier: BSD-2-Clause
// pd_tx_session with its real submodules, GMII frames in, DAC samples and status frames out.
// Every payload word carries its session number and index, so a stale, lost or repeated sample is
// seen at the DAC. The configuration is scrambled as soon as enable is 0.
`timescale 1ns / 1ps
module tb_tx_session;
    import pd_pkg::*;

    localparam int FIFO_AW = 11;  // the longest datagram is 1119 words
    localparam int DESC_AW = 6;
    localparam int WORDS = 1 << FIFO_AW;

    // ------------------------------------------------------------ clocks that can stop
    logic axi_clk = 0, grx_clk = 0, smp_clk = 0, gtx_clk = 0;
    realtime smp_half = 8.138ns;
    realtime grx_half = 4.0ns;
    logic grx_on = 1, smp_on = 1, gtx_on = 1;
    always #5ns axi_clk = ~axi_clk;
    always #(grx_half) if (grx_on || grx_clk) grx_clk = ~grx_clk;
    always #(smp_half) if (smp_on || smp_clk) smp_clk = ~smp_clk;
    always #4.001ns if (gtx_on || gtx_clk) gtx_clk = ~gtx_clk;

    logic axi_rst = 1, smp_rst = 1, gtx_rst = 1;
    logic enable = 0, link_up = 1, snapshot = 0;
    net_cfg_t cfg = '0;
    fmt_t format = FMT_CS16;
    logic two_ch = 1, ch_sel = 0;
    logic [1:0] interp_log2 = 0;
    logic [31:0] start_level = 0, status_period = 1000;
    logic armed, running, snapshot_done;
    tx_in_stats_t in_stats;
    tx_out_stats_t out_stats;
    logic [1:0] speed_mode = SPEED_1G;
    logic [7:0] phy_rxd = 0, gem_rxd;
    logic phy_rx_dv = 0, phy_rx_er = 0, gem_rx_dv, gem_rx_er;
    logic dac_req = 0, dac_rsp_valid, upack_rd_en, upack_rd_valid = 0;
    logic [3:0][15:0] dac_rsp_data, upack_rd_data = 0;
    logic st_pending, st_allowed, st_go = 0, st_tx_en;
    logic [7:0] st_txd;

    pd_tx_session #(.FIFO_AW(FIFO_AW), .DESC_AW(DESC_AW), .START_TIMEOUT(4000)) dut (.*);

    // ------------------------------------------------------------ session bookkeeping
    int ses = 1;                // session being configured or run
    int play_next = 0;          // next word of the session expected at the DAC
    int sent_words = 0;
    longint samples_n = 0;      // stream samples seen in all sessions

    function automatic logic [63:0] word(int s, int i);
        return {16'(s), 16'hA55A, 32'(i + 1)};
    endfunction

    function automatic net_cfg_t ses_cfg(int s);
        return '{host_mac: {24'h02AA00, 24'(s)}, local_mac: {24'h02BB00, 24'(s)},
                 host_ip: 32'h0A01_0000 + 32'(s), local_ip: 32'h0A02_0000 + 32'(s),
                 host_port: 16'(40000 + s), local_port: 16'(20000 + s)};
    endfunction

    task automatic axi_tick(int n = 1);
        repeat (n) @(posedge axi_clk);
        #1ns;
    endtask

    // ------------------------------------------------------------ DAC side
    int dac_every = 1;      // 0: the DAC asks for nothing
    int dac_cnt = 0;
    int off_clocks = 1000;  // smp clocks since enable fell
    int req_n = 0, rsp_n = 0;
    int dma_n = 0;
    logic dma_only = 0;
    logic enable_q = 0;

    always @(negedge enable) off_clocks = 0;

    always @(posedge smp_clk) begin
        dac_cnt <= dac_cnt + 1 >= dac_every ? 0 : dac_cnt + 1;
        dac_req <= dac_every != 0 && dac_cnt == 0 && !smp_rst;
        upack_rd_valid <= upack_rd_en;
        if (upack_rd_en) begin
            dma_n++;
            upack_rd_data <= {32'hDDDD_DDDD, 32'(dma_n)};
        end else begin
            upack_rd_data <= '0;
        end

        off_clocks++;
        // enable_q: when enable falls together with this clock edge, off_clocks is still old
        dma_only = !enable && !enable_q && off_clocks > 12;
        enable_q <= enable;
        if (smp_rst) begin
            req_n = 0;
            rsp_n = 0;
        end else begin
            if (dac_req) req_n++;
        end
        if (dac_rsp_valid && !smp_rst) begin
            rsp_n++;
            if (dma_only) begin
                if (dac_rsp_data[3:2] != 32'hDDDD_DDDD)
                    $fatal(1, "DAC not on the DMA path: %h", dac_rsp_data);
            end
            if (fmt_mode != FM_OFF) begin
                check_sample();
            end else if (dac_rsp_data[3] == 16'(ses - 1) && off_clocks <= 12) begin
                // a fast restart: the stop has not arrived yet
            end else if (dac_rsp_data != 0 && dac_rsp_data[3:2] != 32'hDDDD_DDDD) begin
                if (dac_rsp_data != word(ses, play_next))
                    $fatal(1, "session %0d: DAC got %h, expected %h", ses, dac_rsp_data,
                           word(ses, play_next));
                play_next++;
                samples_n++;
            end
            if (enable && armed && dac_rsp_data[3:2] == 32'hDDDD_DDDD && armed_smp > 4)
                $fatal(1, "DMA sample while armed");
        end
        if (req_n - rsp_n > 3 || req_n < rsp_n) $fatal(1, "DAC requests %0d, responses %0d",
                                                       req_n, rsp_n);
    end
    int armed_smp = 0;
    always @(posedge smp_clk) armed_smp <= armed ? armed_smp + 1 : 0;

    // Bursts in the other formats: random samples in order (zeros are idle DAC clocks), or a
    // constant level through the interpolator
    typedef enum {FM_OFF, FM_ORDER, FM_LEVEL} fmt_mode_t;
    fmt_mode_t fmt_mode = FM_OFF;
    logic [63:0] want_q[$];
    logic [3:0][15:0] level;
    int level_n = 0, nonzero_n = 0;

    function automatic void check_sample();
        logic near;
        if (dac_rsp_data == 0 || dac_rsp_data[3:2] == 32'hDDDD_DDDD) return;
        nonzero_n++;
        if (fmt_mode == FM_ORDER) begin
            if (want_q.size() == 0) $fatal(1, "extra sample %h", dac_rsp_data);
            if (dac_rsp_data != want_q[0])
                $fatal(1, "format: DAC got %h, expected %h", dac_rsp_data, want_q[0]);
            void'(want_q.pop_front());
        end else begin
            near = 1;
            for (int i = 0; i < 4; i++) begin
                int d;
                d = int'($signed(dac_rsp_data[i])) - int'($signed(level[i]));
                if (d > 64 || d < -64) near = 0;
                if (level[i] == 0 && dac_rsp_data[i] != 0) $fatal(1, "sample on the idle channel");
            end
            level_n += int'(near);
        end
    endfunction

    // ------------------------------------------------------------ GMII receive side
    typedef logic [7:0] frame_t[$];

    function automatic logic [31:0] crc32(frame_t f, int from);
        logic [31:0] c = '1;
        for (int i = from; i < f.size(); i++) begin
            c ^= 32'(f[i]);
            repeat (8) c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : c >> 1;
        end
        return c;
    endfunction

    function automatic void put(ref frame_t f, input logic [63:0] v, input int n);
        for (int i = n - 1; i >= 0; i--) f.push_back(v[8*i+:8]);  // network order
    endfunction

    function automatic void finish_frame(ref frame_t f);
        logic [31:0] c;
        c = ~crc32(f, 0);
        for (int i = 0; i < 4; i++) f.push_back(c[8*i+:8]);
    endfunction

    function automatic frame_t stream_frame(int s, int first, int n, bit eob);
        frame_t data;
        logic [63:0] w;
        for (int k = 0; k < n; k++) begin
            w = word(s, first + k);
            for (int i = 0; i < 8; i++) data.push_back(w[8*i+:8]);
        end
        return data_frame(s, 8 * first, data, eob);
    endfunction

    function automatic frame_t data_frame(int s, int offset, frame_t data, bit eob);
        frame_t f;
        net_cfg_t c;
        logic [63:0] w;
        int n;
        n = data.size() / 8;
        c = ses_cfg(s);
        put(f, 64'(c.local_mac), 6);
        put(f, 64'(c.host_mac), 6);
        put(f, 64'h0800_4500, 4);
        put(f, 64'(20 + 8 + 16 + 8 * n), 2);
        put(f, 64'h0000_4000_4011_0000, 8);  // header checksum is not checked by the PL
        put(f, 64'(c.host_ip), 4);
        put(f, 64'(c.local_ip), 4);
        put(f, 64'(c.host_port), 2);
        put(f, 64'(c.local_port), 2);
        put(f, 64'(8 + 16 + 8 * n), 2);
        put(f, 0, 2);
        for (int i = 0; i < 4; i++) f.push_back(IQNET_TX_MAGIC[8*i+:8]);
        for (int i = 0; i < 4; i++) f.push_back(8'(0));
        w = 64'(offset) | 64'(eob) << 48;
        for (int i = 0; i < 8; i++) f.push_back(w[8*i+:8]);
        foreach (data[i]) f.push_back(data[i]);
        finish_frame(f);
        return f;
    endfunction

    semaphore line = new(1);
    int bg_sent = 0, bg_got = 0;
    frame_t bg_q[$];
    int gem_stream = 0;  // frames of the current session that reached the GEM
    int gem_other = 0;

    task automatic send_frame(frame_t f);
        line.get();
        for (int i = 0; i < 8 + f.size(); i++) begin
            @(posedge grx_clk);
            #0.5ns;
            phy_rx_dv = 1;
            phy_rxd   = i < 7 ? 8'h55 : i == 7 ? 8'hD5 : f[i-8];
        end
        @(posedge grx_clk);
        #0.5ns;
        phy_rx_dv = 0;
        phy_rxd   = 0;
        repeat (12) @(posedge grx_clk);
        line.put();
    endtask

    task automatic send_bg();
        frame_t f;
        put(f, 64'hFFFF_FFFF_FFFF, 6);
        put(f, 64'h0203_0405_0607, 6);
        put(f, 64'h88B5, 2);
        repeat ($urandom_range(46, 200)) f.push_back(8'($urandom));
        finish_frame(f);
        bg_q.push_back(f);
        bg_sent++;
        send_frame(f);
    endtask

    frame_t gem_f;
    always @(posedge grx_clk) begin
        if (gem_rx_dv) begin
            gem_f.push_back(gem_rxd);
        end else if (gem_f.size() != 0) begin
            if (gem_f.size() > 8 + 14 && gem_f[20] == 8'h88 && gem_f[21] == 8'hB5) begin
                frame_t want;
                want = bg_q.pop_front();
                if (gem_f.size() != want.size() + 8) $fatal(1, "GEM frame length");
                foreach (want[i]) if (gem_f[i+8] != want[i]) $fatal(1, "GEM frame byte %0d", i);
                bg_got++;
            end else if (gem_f.size() > 60 && gem_f[60 - 10] == 8'h49) begin
                // Late frames of an earlier session are strangers to this one
                if ({gem_f[73], gem_f[72]} == 16'(ses)) gem_stream++;
            end else begin
                gem_other++;
            end
            gem_f.delete();
        end
    end

    // ------------------------------------------------------------ arbiter and status frames
    int go_wait = 0;
    int st_n = 0, st_seq = 0, st_ses = 0;
    longint st_consumed = 0;
    frame_t st_f;
    logic granted = 0;
    logic st_skip = 0;
    int go_age = 0;

    always @(posedge gtx_clk) begin
        st_go <= 0;
        if (!granted && st_pending && st_allowed) begin
            if (go_wait == 0) begin
                st_go   <= 1;
                granted <= 1;
            end else begin
                go_wait <= go_wait - 1;
            end
        end
        go_age <= granted ? go_age + 1 : 0;
        if (go_age == 4 && !st_tx_en && !gtx_rst)
            $fatal(1, "a granted status frame did not start");
        if (st_tx_en) st_f.push_back(st_txd);
        if (granted && !st_tx_en && st_f.size() != 0) begin
            granted <= 0;
            go_wait <= $urandom_range(20);
            if (!gtx_rst && !st_skip) check_status();
            st_f.delete();
        end
        if (gtx_rst) begin
            granted <= 0;
            st_f.delete();
        end
    end

    function automatic logic [63:0] le(int at, int n);
        le = 0;
        for (int i = 0; i < n; i++) le[8*i+:8] = st_f[at+i];
    endfunction
    function automatic logic [63:0] be(int at, int n);
        be = 0;
        for (int i = 0; i < n; i++) be = be << 8 | 64'(st_f[at+i]);
    endfunction

    function automatic void check_status();
        int s;
        net_cfg_t c;
        if (st_f.size() != 8 + 14 + 20 + 8 + 64 + 4) $fatal(1, "status length %0d", st_f.size());
        if (crc32(st_f, 8) != 32'hDEBB_20E3) $fatal(1, "status FCS");
        c.host_mac   = 48'(be(8, 6));
        c.local_mac  = 48'(be(14, 6));
        c.local_ip   = 32'(be(34, 4));
        c.host_ip    = 32'(be(38, 4));
        c.local_port = 16'(be(42, 2));
        c.host_port  = 16'(be(44, 2));
        s = int'(c.host_mac[23:0]);
        if (c != ses_cfg(s)) $fatal(1, "status with mixed addresses %h", c);
        // The configuration may not change while a frame uses it, however late it is
        if (c != dut.cfg_q.net) $fatal(1, "status of session %0d in %0d", s, ses);
        if (s != st_ses) begin
            st_ses      = s;
            st_seq      = 0;
            st_consumed = 0;
        end
        if (le(50, 4) != 64'(IQNET_STATUS_MAGIC)) $fatal(1, "status magic");
        if (le(54, 4) != 64'(st_seq)) $fatal(1, "status seq %0d, expected %0d", le(54, 4), st_seq);
        st_seq++;
        if (longint'(le(58, 8)) < st_consumed) $fatal(1, "consumed went back");
        st_consumed = longint'(le(58, 8));
        // Counters of the previous session must not show up
        if (s == ses && (le(58, 8) > 64'(8 * sent_words) || le(66, 8) > 64'(8 * sent_words)))
            $fatal(1, "stale status: consumed %0d, received %0d, sent %0d", le(58, 8), le(66, 8),
                   8 * sent_words);
        if (le(98, 4) != 64'(8 * WORDS)) $fatal(1, "capacity %0d", le(98, 4));
        st_n++;
    endfunction

    // ------------------------------------------------------------ session tasks
    int fixed_period = 0;
    task automatic start(int level = 0, fmt_t f = FMT_CS16, logic two = 1, logic sel = 0,
                         logic [1:0] interp = 0);
        ses++;
        play_next  = 0;
        sent_words = 0;
        cfg           = ses_cfg(ses);
        format        = f;
        two_ch        = two;
        ch_sel        = sel;
        interp_log2   = interp;
        start_level   = 32'(level);
        status_period = $urandom_range(1) ? $urandom_range(300, 1500) : $urandom_range(5, 30);
        if (fixed_period != 0) status_period = 32'(fixed_period);
        enable        = 1;
        axi_tick(1);
    endtask

    // As a driver that rewrites the registers right after enable = 0
    task automatic stop();
        enable = 0;
        axi_tick(1);
        cfg           = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
        format        = fmt_t'(3'($urandom_range(4)));
        two_ch        = 1'($urandom);
        ch_sel        = 1'($urandom);
        interp_log2   = 2'($urandom);
        start_level   = $urandom;
        status_period = $urandom_range(1, 5);
    endtask

    task automatic wait_armed(string what);
        for (int i = 0; i < 20000 && !armed; i++) axi_tick(1);
        if (!armed) $fatal(1, "%s: not armed", what);
    endtask

    task automatic wait_off(string what);
        for (int i = 0; i < 3000 && armed; i++) axi_tick(1);
        if (armed) $fatal(1, "%s: armed after stop", what);
    endtask

    task automatic never_armed(string what);
        repeat (3000) begin
            axi_tick(1);
            if (armed) $fatal(1, "%s: armed without a clock", what);
        end
    endtask

    task automatic snap();
        logic [63:0] received, consumed;
        received = dut.g_stats.received;
        consumed = dut.s_stats.consumed;
        snapshot = 1;
        axi_tick(1);
        snapshot = 0;
        if (snapshot_done) $fatal(1, "stale snapshot_done");
        for (int i = 0; i < 2000 && !snapshot_done; i++) axi_tick(1);
        if (!snapshot_done) $fatal(1, "no snapshot_done");
        // Within one session the counters are at least as new as the request
        if (armed && (in_stats.received < received || out_stats.consumed < consumed))
            $fatal(1, "snapshot older than its request");
    endtask

    // n words in datagrams, never more than the FIFO can take
    task automatic stream(int n, bit eob, int dg_max = 100);
        int len, s;
        s = ses;
        while (sent_words < n && enable && s == ses) begin
            len = 3 * $urandom_range(1, dg_max / 3);
            if (sent_words + len > n) len = n - sent_words;
            while (sent_words + len - play_next > WORDS - 80 && enable) axi_tick(1);
            if (!enable) break;
            if ($urandom_range(4) == 0) send_bg();
            if (s != ses || !enable) break;
            sent_words += len;
            send_frame(stream_frame(s, sent_words - len, len, eob && sent_words == n));
        end
    endtask

    task automatic wait_played(int n, string what);
        for (int i = 0; i < 400000 && play_next < n; i++) axi_tick(1);
        if (play_next != n) $fatal(1, "%s: played %0d of %0d", what, play_next, n);
    endtask

    // A burst that fits the FIFO, played without a hole
    int bursts = 0;
    task automatic clean_burst(string what);
        int n, dg, gs;
        n  = 3 * $urandom_range(1, (WORDS - 200) / 3);
        gs = gem_stream;
        start(8 * WORDS);
        wait_armed(what);
        stream(n, 1);
        wait_played(n, what);
        repeat (300) @(posedge smp_clk);
        snap();
        if (play_next != n) $fatal(1, "%s: extra samples", what);
        if (in_stats.bytes != 64'(8 * n) || in_stats.received != 64'(8 * n)
            || out_stats.consumed != 64'(8 * n) || out_stats.underflows != 0
            || out_stats.underflow_samples != 0 || out_stats.fill != 0 || in_stats.gaps != 0
            || in_stats.late != 0 || in_stats.drops != 0 || in_stats.bad != 0 || running)
            $fatal(1, "%s: counters %p %p", what, in_stats, out_stats);
        dg = int'(in_stats.datagrams);
        if (dg < (n + 98) / 99) $fatal(1, "%s: datagrams %0d", what, dg);
        if (gem_stream != gs) $fatal(1, "%s: stream frames reached the GEM", what);
        bursts++;
    endtask

    // ------------------------------------------------------------ formats, contract section 2
    function automatic logic [11:0] bits12(frame_t data, int lane, int lanes, int k);
        int bit_at;
        logic [11:0] v;
        // byte j of the bit stream of one rail: 16-bit units of the rails follow each other
        for (int b = 0; b < 12; b++) begin
            bit_at = 12 * k + b;
            v[11-b] = data[(bit_at/16)*2*lanes + 2*lane + (bit_at/8)%2][7-bit_at%8];
        end
        return v;
    endfunction

    function automatic void expect_samples(frame_t data, fmt_t f, logic two, logic sel);
        int lanes, n;
        logic [3:0][15:0] v;
        lanes = two ? 4 : 2;
        n = f == FMT_CS12 ? data.size() * 8 / 12 / lanes
            : data.size() / lanes / (f == FMT_CS8 ? 1 : 2);
        for (int k = 0; k < n; k++) begin
            v = '0;
            for (int l = 0; l < lanes; l++) begin
                logic [15:0] x;
                case (f)
                    FMT_CS16: x = {data[2*(k*lanes+l)+1], data[2*(k*lanes+l)]};
                    FMT_CS8:  x = {data[k*lanes+l], 8'd0};
                    default:  x = {bits12(data, l, lanes, k), 4'd0};
                endcase
                v[!two && sel ? l + 2 : l] = x;
            end
            if (v != 0) want_q.push_back(v);
        end
    endfunction

    task automatic format_burst(fmt_t f, logic two, logic sel);
        int sizes[4], total, n;
        frame_t data;
        sizes = '{f == FMT_CS12 && two ? 48 : 24, 1440, 8928, f == FMT_CS12 && two ? 8928 : 8952};
        sizes.shuffle();
        fmt_mode = FM_ORDER;
        want_q.delete();
        start(8 * WORDS, f, two, sel);
        wait_armed("format");
        total = 0;
        foreach (sizes[i]) begin
            // Two of the long ones fill the FIFO
            while (total + sizes[i] - int'(dut.s_stats.consumed) > 8 * WORDS - 400) axi_tick(1);
            data.delete();
            repeat (sizes[i]) data.push_back(8'($urandom));
            expect_samples(data, f, two, sel);
            send_frame(data_frame(ses, total, data, i == 3));
            total += sizes[i];
            sent_words = total / 8;
        end
        for (int i = 0; i < 400000 && want_q.size() != 0; i++) axi_tick(1);
        n = want_q.size();
        if (n != 0) $fatal(1, "format %0d %0d: %0d samples missing", f, two, n);
        repeat (300) @(posedge smp_clk);
        snap();
        if (in_stats.bytes != 64'(total) || out_stats.consumed != 64'(total) || in_stats.bad != 0
            || in_stats.drops != 0) $fatal(1, "format: counters %p %p", in_stats, out_stats);
        stop();
        wait_off("format");
        fmt_mode = FM_OFF;
    endtask

    task automatic interp_burst(fmt_t f, logic two, logic sel, logic [1:0] interp);
        frame_t data;
        int n, factor;
        fmt_mode  = FM_LEVEL;
        level_n   = 0;
        nonzero_n = 0;
        factor    = 1 << interp;
        level     = {16'h1000, -16'sh2000, 16'h3000, -16'sh5000};
        if (!two) level = sel ? {level[1:0], 32'd0} : {32'd0, level[1:0]};
        start(8 * WORDS, f, two, sel, interp);
        wait_armed("interpolation");
        // CS16 or CS8
        while (data.size() < 2880) begin
            for (int l = 0; l < (two ? 4 : 2); l++) begin
                logic [15:0] x;
                x = level[!two && sel ? l + 2 : l];
                if (f == FMT_CS16) data.push_back(x[7:0]);
                data.push_back(x[15:8]);
            end
        end
        n = 2880 / (two ? 4 : 2) / (f == FMT_CS16 ? 2 : 1);
        sent_words = 360;
        send_frame(data_frame(ses, 0, data, 1));
        while (!dut.s_stats.running) axi_tick(1);
        while (dut.s_stats.running) axi_tick(1);
        if (level_n < (n - 40) * factor || level_n > (n + 4) * factor
            || nonzero_n < n * factor || nonzero_n > (n + 64) * factor)
            $fatal(1, "x%0d: %0d samples in, %0d at the level, %0d out", factor, n, level_n,
                   nonzero_n);
        stop();
        wait_off("interpolation");
        fmt_mode = FM_OFF;
    endtask

    // Rules that hold in any situation
    always @(posedge gtx_clk)
        if (st_tx_en && !enable && !armed && !gtx_rst) $fatal(1, "status frame after armed fell");
    always @(posedge axi_clk) if (running && !armed) $fatal(1, "running without armed");

    int st_before, seen_other;

    initial begin
        axi_tick(10);
        axi_rst = 0;
        // smp and gtx still in reset: an enable now must wait for them
        start(0);
        never_armed("reset");
        @(posedge smp_clk) #1ns smp_rst = 0;
        @(posedge gtx_clk) #1ns gtx_rst = 0;
        wait_armed("after reset");
        stop();
        wait_off("after reset");
        repeat (200) @(posedge smp_clk);
        if (!dma_only || dma_n == 0) $fatal(1, "no DMA samples");

        // Bursts, different sample clocks and link between the sessions
        for (int i = 0; i < 12; i++) begin
            smp_half  = 8.138ns * (i % 4 == 3 ? 12.0 : i % 4 + 1);
            dac_every = i % 3 + 1;
            clean_burst("burst");
            stop();
            wait_off("burst");
            snap();  // counters survive the stop
            if (in_stats.bytes != out_stats.consumed || in_stats.bytes == 0)
                $fatal(1, "counters lost at stop");
            send_bg();
        end
        if (st_n == 0) $fatal(1, "no status frames");
        $display("bursts: %0d, status frames %0d", bursts, st_n);

        // Every format and channel selection, with the shortest and the longest datagrams
        smp_half  = 8.138ns;
        dac_every = 1;
        for (int f = 0; f < 3; f++) begin
            format_burst(fmt_t'(f), 1, 0);
            format_burst(fmt_t'(f), 0, 0);
            format_burst(fmt_t'(f), 0, 1);
        end
        for (int i = 0; i < 4; i++) interp_burst(FMT_CS16, 1'(i != 2), 1, 2'(i));
        interp_burst(FMT_CS8, 0, 0, 1);

        // start_level: bytes, rounded up to words; nothing is played below it
        for (int i = 0; i < 3; i++) begin
            // 33 words are not enough for 33 words and one byte
            start(i == 0 ? 8 * 33 + 1 : i == 1 ? 8 * 33 : 32'h0010_0000);
            wait_armed("level");
            stream(30, 0, 30);
            sent_words += 3;
            send_frame(stream_frame(ses, 30, 3, 0));
            repeat (1000) @(posedge smp_clk);
            if ((play_next != 0) != (i == 1)) $fatal(1, "start level %0d", start_level);
            if (i == 0) begin
                sent_words += 3;
                send_frame(stream_frame(ses, 33, 3, 0));
                repeat (200) @(posedge smp_clk);
                if (play_next != 36) $fatal(1, "start level not seen");
            end
            stop();
            wait_off("level");
        end

        // The status period is in gtx clocks
        fixed_period = 500;
        start(0);
        wait_armed("period");
        st_before = st_n;
        repeat (50000) @(posedge gtx_clk);
        if (st_n - st_before < 98 || st_n - st_before > 101)
            $fatal(1, "%0d status frames in 100 periods", st_n - st_before);
        fixed_period = 0;
        stop();
        wait_off("period");

        // Continuous streams, aborted at a random moment with frames still arriving; the next
        // session starts at once, sometimes after a single axi clock of enable = 0.
        for (int i = 0; i < 60; i++) begin
            smp_half  = 8.138ns * $urandom_range(1, 6);
            dac_every = $urandom_range(1, 8);
            start($urandom_range(4000));
            wait_armed("stream");
            fork
                stream(20000, 0);
            join_none
            axi_tick($urandom_range(1, 12000));
            if ($urandom_range(1) == 0) repeat (5) snap();
            stop();
            if ($urandom_range(1) == 0) axi_tick($urandom_range(400));
        end
        wait_off("stream");
        $display("aborted streams: %0d samples played", samples_n);
        smp_half  = 8.138ns;
        dac_every = 1;
        clean_burst("after aborted streams");
        stop();

        // A request right after a datagram was accepted has to show it
        start(8 * WORDS);
        wait_armed("snapshot");
        fork
            stream(900, 0);
        join_none
        while (sent_words < 900) begin
            logic [63:0] received;
            received = dut.g_stats.received;
            while (dut.g_stats.received == received) @(posedge grx_clk);
            axi_tick(1);
            snap();
        end
        wait fork;
        stop();
        wait_off("snapshot");

        // Underflow without EOB, start by the timeout
        start(8 * WORDS);
        wait_armed("underflow");
        stream(300, 0);
        wait_played(300, "underflow");
        repeat (3000) @(posedge smp_clk);
        snap();
        if (out_stats.underflows != 1 || out_stats.underflow_samples == 0)
            $fatal(1, "underflow counters %p", out_stats);
        stop();
        wait_off("underflow");

        // A full FIFO: the DAC stands, whole datagrams are dropped, the rest is intact
        dac_every = 0;
        start(8 * WORDS);
        wait_armed("full");
        for (int i = 0; i < 25; i++) begin
            sent_words += 99;
            send_frame(stream_frame(ses, 99 * i, 99, 0));
        end
        snap();
        if (in_stats.drops == 0 || in_stats.drops + in_stats.datagrams != 25
            || in_stats.bytes < 64'(8 * (WORDS - 99 - 40)))
            $fatal(1, "full FIFO counters %p", in_stats);
        dac_every = 1;
        wait_played(99 * int'(in_stats.datagrams), "full");
        stop();
        wait_off("full");

        // Data left in the FIFO by a stop while the DAC stands
        for (int i = 0; i < 5; i++) begin
            dac_every = 0;
            start(8 * WORDS);
            wait_armed("leftover");
            stream(600, i[0]);
            stop();
            if (i != 2) wait_off("leftover");
            dac_every = 1;
            clean_burst("after leftover");
            stop();
        end
        wait_off("leftover");
        snap();
        if (out_stats.fill != 0) $fatal(1, "FIFO not emptied after the stop");

        // No session and no 1G link: everything goes to the GEM, no status frame is granted
        seen_other = gem_stream;
        send_frame(stream_frame(ses, 0, 30, 1));
        repeat (200) @(posedge grx_clk);
        if (gem_stream != seen_other + 1) $fatal(1, "disabled: frame did not reach the GEM");
        speed_mode = 2'b01;
        start(0);
        wait_armed("100M");
        repeat (100) @(posedge gtx_clk);
        st_before = st_n;
        send_frame(stream_frame(ses, 0, 30, 1));
        repeat (4000) @(posedge gtx_clk);
        if (gem_stream != seen_other + 2) $fatal(1, "100M: frame did not reach the GEM");
        if (st_n != st_before) $fatal(1, "100M: status frame");
        speed_mode = SPEED_1G;
        link_up = 0;
        repeat (4000) @(posedge gtx_clk);
        if (st_n != st_before) $fatal(1, "link down: status frame");
        link_up = 1;
        repeat (4000) @(posedge gtx_clk);
        if (st_n == st_before) $fatal(1, "link up: no status frame");
        stop();
        wait_off("100M");

        // Every clock is needed to start
        for (int i = 0; i < 3; i++) begin
            if (i == 0) grx_on = 0;
            if (i == 1) smp_on = 0;
            if (i == 2) gtx_on = 0;
            axi_tick(20);
            start(0);
            never_armed("stopped clock");
            if (i == 0) begin
                // A dead receive clock must not hold the DAC
                stop();
                wait_off("stop without grx");
                repeat (50) @(posedge smp_clk);
                if (!dma_only) $fatal(1, "checker");
                start(0);
                never_armed("stopped clock again");
            end
            grx_on = 1;
            smp_on = 1;
            gtx_on = 1;
            wait_armed("clock back");
            stop();
            wait_off("clock back");
            clean_burst("after a stopped clock");
            stop();
            wait_off("after a stopped clock");
        end

        // A clock that stops in the middle of a session while enable makes a short pulse
        for (int i = 0; i < 12; i++) begin
            start(0);
            wait_armed("pause");
            dac_every = 6;
            fork
                stream(500, 0);
            join_none
            axi_tick($urandom_range(200, 3000));
            case (i % 3)
                0: grx_on = 0;
                1: smp_on = 0;
                2: gtx_on = 0;
            endcase
            axi_tick(20);
            stop();
            axi_tick($urandom_range(30));
            dac_every = 1;
            start(0);
            never_armed("pause");
            grx_on = 1;
            smp_on = 1;
            gtx_on = 1;
            wait_armed("pause over");
            // The domain that stood still must have restarted too
            stream(300, 1);
            wait_played(300, "pause over");
            snap();
            if (in_stats.received != 2400 || out_stats.consumed != 2400 || in_stats.gaps != 0
                || in_stats.late != 0) $fatal(1, "counters after a pause");
            stop();
            wait fork;
            wait_off("pause over");
            clean_burst("after a pause");
            stop();
        end

        // enable and the clocks at random
        for (int i = 0; i < 400; i++) begin
            if ($urandom_range(3) == 0) begin
                {grx_on, smp_on, gtx_on} = 3'($urandom);
                smp_half = 8.138ns * $urandom_range(1, 20);
                grx_half = $urandom_range(3) == 0 ? 200ns : 4ns;
            end
            start(0);
            axi_tick($urandom_range($urandom_range(1) ? 3 : 100));
            stop();
            axi_tick($urandom_range($urandom_range(1) ? 2 : 60));
        end
        grx_on   = 1;
        smp_on   = 1;
        gtx_on   = 1;
        smp_half = 8.138ns;
        grx_half = 4ns;
        clean_burst("after random enable");

        // A reset of one side restarts the session
        for (int i = 0; i < 2; i++) begin
            stream(sent_words + 300, 0);
            st_skip = 1;  // the restart has the same addresses
            if (i == 0) begin
                @(posedge smp_clk) #1ns smp_rst = 1;
                repeat (3) @(posedge smp_clk);
                #1ns smp_rst = 0;
            end else begin
                @(posedge gtx_clk) #1ns gtx_rst = 1;
                repeat (3) @(posedge gtx_clk);
                #1ns gtx_rst = 0;
            end
            for (int k = 0; k < 100 && armed; k++) axi_tick(1);
            if (armed) $fatal(1, "armed survived a reset");
            play_next  = 0;
            sent_words = 0;
            wait_armed("restart");
            st_ses  = 0;
            st_skip = 0;
            snap();
            if (in_stats.received != 0 || out_stats.consumed != 0) $fatal(1, "restart counters");
            stream(300, 1);
            wait_played(300, "restart");
            stop();
            wait_off("restart");
            clean_burst("after a reset");
        end
        stop();

        // A snapshot needs both data clocks, a repeated request does not confuse it
        wait_off("end");
        smp_on = 0;
        axi_tick(20);
        snapshot = 1;
        axi_tick(1);
        snapshot = 0;
        axi_tick(2000);
        if (snapshot_done) $fatal(1, "snapshot without smp_clk");
        snapshot = 1;
        axi_tick(1);
        snapshot = 0;
        axi_tick(1);
        if (snapshot_done) $fatal(1, "repeated snapshot");
        smp_on = 1;
        axi_tick(200);
        if (!snapshot_done) $fatal(1, "snapshot after smp_clk came back");

        repeat (300) @(posedge grx_clk);
        if (bg_got != bg_sent || bg_q.size() != 0)
            $fatal(1, "other frames: sent %0d, got %0d", bg_sent, bg_got);
        $display("sessions %0d, bursts %0d, samples %0d, status %0d, other frames %0d", ses,
                 bursts, samples_n, st_n, bg_got);
        $display("PASS tb_tx_session");
        $finish;
    end
    initial #60ms $fatal(1, "timeout");
endmodule
