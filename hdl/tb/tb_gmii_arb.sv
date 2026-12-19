// SPDX-License-Identifier: BSD-2-Clause
// pd_gmii_arb with random traffic of all three sources. The checker knows every byte that was
// offered, follows the grants and checks content, order, IFG, priority and delay of the output.
// Three instances run side by side: the real depth with two model sources, the real depth with
// the real pd_status_framer, and tiny FIFOs where GEM overflows on purpose.
`timescale 1ns / 1ps

// A frame source with the pending/go/tx_en handshake of the framers. txd is junk outside frames.
module src_model (
    input  logic       clk,
    input  logic       rst,
    output logic       pending,
    input  logic       go,
    output logic [7:0] txd,
    output logic       tx_en
);
    int  len_min = 100, len_max = 100;
    int  think = 0;       // maximum number of cycles between a frame and the next pending
    int  budget = 0;      // frames still to offer
    int  latency = 1;
    bit  dead = 0;        // take the grant and never answer
    int  grants = 0;

    int  left = 0, wait_n = 0, lat_n = 0;

    initial begin
        pending = 0;
        tx_en = 0;
        txd = 0;
    end

    always @(posedge clk) if (!rst) begin
        txd <= 8'($urandom);
        tx_en <= 1'b0;
        if (lat_n > 0) begin
            lat_n <= lat_n - 1;
            tx_en <= lat_n == 1;
        end else if (left > 1) begin
            left  <= left - 1;
            tx_en <= 1'b1;
        end else if (go) begin
            if (!pending) $fatal(1, "%m: go without pending");
            grants++;
            pending <= 1'b0;
            wait_n  <= $urandom_range(think);
            if (!dead) begin
                left  <= $urandom_range(len_min, len_max);
                lat_n <= latency - 1;
                tx_en <= latency == 1;
            end
        end else if (!pending && budget > 0) begin
            if (left != 0) begin
                left <= 0;
            end else if (wait_n > 0) begin
                wait_n <= wait_n - 1;
            end else begin
                pending <= 1'b1;
                budget--;
            end
        end else if (!pending) begin
            left <= 0;
        end
    end
endmodule

module arb_env #(
    parameter int DEPTH   = 16384,
    parameter bit REAL_ST = 0,
    parameter bit DROPS   = 0      // GEM frames may be lost, but only whole or marked
) (
    input logic clk
);
    localparam int LATENCY = 5;
    localparam int IFG = 12;

    logic rst = 1, clear = 0;
    logic [7:0] gem_txd = 0, phy_txd, st_txd, rx_txd;
    logic gem_tx_en = 0, gem_tx_er = 0, phy_tx_en, phy_tx_er;
    logic st_pending, st_go, st_tx_en, rx_pending, rx_go, rx_tx_en;
    logic st_allowed = 1, rx_allowed = 1;
    logic [63:0] linux_frames, linux_drops;

    pd_gmii_arb #(.LINUX_DEPTH(DEPTH)) dut (.*);

    logic       st_run = 0;
    logic [31:0] st_period = 2000;
    if (REAL_ST) begin : g_st
        pd_pkg::net_cfg_t cfg = {7{32'h1234_5678}};
        logic busy;
        pd_status_framer u_st (
            .clk, .rst, .run(st_run), .period(st_period), .cfg, .in_stats('1), .out_stats('0),
            .capacity(32'd262144), .pending(st_pending), .busy, .go(st_go), .txd(st_txd),
            .tx_en(st_tx_en));
    end else begin : g_st
        src_model u_st (
            .clk, .rst, .pending(st_pending), .go(st_go), .txd(st_txd), .tx_en(st_tx_en));
    end
    src_model u_rx (.clk, .rst, .pending(rx_pending), .go(rx_go), .txd(rx_txd), .tx_en(rx_tx_en));

    // GEM stimulus: one word {en, er, d} per clock; idle cycles are explicit.
    logic [9:0] gem_s[$];

    task automatic gem_idle(input int n);
        repeat (n) gem_s.push_back({1'b0, 1'b0, 8'($urandom)});
    endtask

    task automatic gem_frame(input int len, input int er_n, input int gap);
        int base = gem_s.size();
        repeat (len) gem_s.push_back({1'b1, 1'b0, 8'($urandom)});
        repeat (er_n) gem_s[base+$urandom_range(len-1)][8] = 1'b1;
        gem_idle(gap);
    endtask

    longint cycle = 0;
    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (gem_s.size() != 0) {gem_tx_en, gem_tx_er, gem_txd} <= gem_s.pop_front();
        else {gem_tx_en, gem_tx_er, gem_txd} <= '0;
        if ($urandom_range(999) < allow_toggle) st_allowed <= !st_allowed;
        if ($urandom_range(999) < allow_toggle) rx_allowed <= !rx_allowed;
    end
    int allow_toggle = 0;

    // Offered and not yet seen on the output.
    typedef struct {
        logic       last;
        logic       er;
        logic [7:0] d;
        longint     at;
    } word_t;
    word_t gem_q[$], str_q[$];
    int gem_in = 0, gem_out = 0, st_out = 0, rx_out = 0, aborted = 0;

    bit     granted = 0, in_frame = 0, cur_str = 0, cur_rx = 0, gnt_rx = 0;
    bit     prev_en = 0, last_seen = 0;
    int     idle = 1000, level_max = 0, gap_min = 1000;
    bit     exact = 0;         // no PL traffic: the output is a delayed copy of the input
    longint max_wait = 0;      // longest delay of a GEM frame
    logic   st_req_d = 0, rx_req_d = 0, go_d = 0;
    bit     gem_seen_d = 0;    // a GEM byte was inside the arbiter in the last cycle
    string  order = "";
    bit     rec_order = 0;
    logic [8:0] out_f[$];      // DROPS: all GEM frames seen on the output
    int     out_len[$];        // and their lengths
    int     out_n = 0;

    function automatic void fail(input string s);
        $fatal(1, "%m cycle %0d: %s", cycle, s);
    endfunction

    // DROPS: the output frames must be a subsequence of the input frames; a frame that differs
    // must be a truncated one that ends with a tx_er byte. Runs when all input frames are known:
    // a truncated frame can leave while its input is still coming.
    task automatic match_dropped;
        int n = out_len.pop_front();
        forever begin
            int same = 0, len = 0;
            logic er_ok;
            if (gem_q.size() == 0) fail("frame that GEM did not send");
            while (!gem_q[len].last) len++;
            len++;
            while (same < n && same < len
                   && out_f[same] == {gem_q[same].er, gem_q[same].d}) same++;
            repeat (len) void'(gem_q.pop_front());
            er_ok = out_f[n-1][8];
            if (same == n && n == len) begin
                gem_out++;
                break;
            end
            if (er_ok && same >= n - 1 && n - 1 < len && n > DEPTH) begin
                aborted++;
                break;
            end
        end
        repeat (n) void'(out_f.pop_front());
    endtask

    always @(posedge clk) if (!rst) begin
        word_t w;
        if ($isunknown({phy_tx_en, st_go, rx_go})) fail("unknown outputs");
        if (int'(dut.level) > level_max) level_max = int'(dut.level);

        // Grants.
        if (st_go && rx_go) fail("two grants");
        if (st_go || rx_go) begin
            if (go_d) fail("go is longer than one cycle");
            if (gem_seen_d) fail("grant over a GEM frame");
            if (granted || in_frame) fail("grant inside a frame");
            if (st_go && !st_req_d) fail("status grant without request");
            if (rx_go && !rx_req_d) fail("data grant without request");
            if (rx_go && st_req_d) fail("data before status");
            granted = 1;
            gnt_rx = rx_go;
        end
        go_d = st_go || rx_go;
        st_req_d = st_pending && st_allowed;
        rx_req_d = rx_pending && rx_allowed;

        // Output.
        if (phy_tx_en) begin
            if (!prev_en) begin
                if (idle < IFG) fail($sformatf("IFG %0d", idle));
                if (idle < gap_min) gap_min = idle;
                in_frame = 1;
                cur_str = granted && str_q.size() != 0;
                cur_rx = gnt_rx;
                if (cur_str) granted = 0;
                if (rec_order) order = {order, !cur_str ? "L" : cur_rx ? "R" : "S"};
            end
            if (cur_str) begin
                if (str_q.size() == 0) fail("extra PL byte");
                w = str_q.pop_front();
                if (phy_txd != w.d || phy_tx_er) fail("PL byte altered");
                last_seen = str_q.size() == 0;
            end else if (DROPS) begin
                out_f.push_back({phy_tx_er, phy_txd});
                out_n++;
                last_seen = 1;
            end else begin
                if (gem_q.size() == 0) fail("extra GEM byte");
                w = gem_q.pop_front();
                if ({phy_tx_er, phy_txd} != {w.er, w.d}) fail("GEM byte altered");
                if (!prev_en && cycle - w.at > max_wait) max_wait = cycle - w.at;
                if (cycle - w.at < LATENCY || (exact && cycle - w.at != LATENCY))
                    fail($sformatf("GEM delay %0d", cycle - w.at));
                if (prev_en && last_seen) fail("GEM frames merged");
                last_seen = w.last;
            end
            idle = 0;
        end else begin
            if (prev_en) begin
                if (!last_seen) fail("frame cut");
                in_frame = 0;
                if (!cur_str && DROPS) begin
                    out_len.push_back(out_n);
                    out_n = 0;
                end else if (!cur_str) gem_out++;
                else if (cur_rx) rx_out++;
                else st_out++;
            end
            if (phy_tx_er) fail("tx_er outside a frame");
            idle++;
        end
        prev_en = phy_tx_en;

        // What goes in. A model source answers one cycle after go, the arbiter needs one more.
        if (st_tx_en && rx_tx_en) fail("testbench: two PL frames");
        if (st_tx_en) str_q.push_back('{0, 0, st_txd, cycle});
        if (rx_tx_en) str_q.push_back('{0, 0, rx_txd, cycle});
        gem_seen_d = gem_tx_en || (!DROPS && gem_q.size() != 0);
        if (gem_tx_en) begin
            gem_q.push_back('{0, gem_tx_er, gem_txd, cycle});
            gem_in_f = 1;
        end else if (gem_in_f) begin
            gem_q[gem_q.size()-1].last = 1;
            gem_in_f = 0;
            gem_in++;
        end
    end
    bit gem_in_f = 0;

    // Waits until everything that was queued has left and checks the totals.
    task automatic drain;
        int quiet_n = 0;
        while (quiet_n < 60) begin
            @(posedge clk);
            quiet_n = (gem_s.size() == 0 && !phy_tx_en && !gem_tx_en && dut.level == 0
                       && !(st_pending && st_allowed) && !(rx_pending && rx_allowed)
                       && u_rx.budget == 0) ? quiet_n + 1 : 0;
        end
        if (str_q.size() != 0) fail("PL bytes lost");
        if (DROPS) begin
            while (out_len.size() != 0) match_dropped();
            gem_q.delete();
        end else if (gem_q.size() != 0 || gem_in != gem_out) fail("GEM frames lost");
        if (linux_frames != 64'(gem_out)) fail("linux_frames");
        if (linux_drops != 64'(gem_in - gem_out)) fail("linux_drops");
    endtask

    task automatic reset_counts;
        @(posedge clk) clear <= 1;
        @(posedge clk) clear <= 0;
        @(posedge clk);
        @(posedge clk);
        if (linux_frames != 0 || linux_drops != 0) fail("clear");
        gem_in = 0;
        gem_out = 0;
        st_out = 0;
        rx_out = 0;
        aborted = 0;
        level_max = 0;
        gap_min = 1000;
        max_wait = 0;
    endtask

    function automatic int rand_gap();
        case ($urandom_range(4))
            0, 1:    return IFG;
            2:       return $urandom_range(IFG, IFG + 6);
            3:       return $urandom_range(IFG, 300);
            default: return $urandom_range(IFG, 4000);
        endcase
    endfunction
endmodule

module tb_gmii_arb;
    localparam int JUMBO = 8 + 14 + 20 + 8 + 16 + 8952 + 4;
    localparam int STATUS = 118;

    logic clk = 0;
    always #4 clk = ~clk;

    arb_env a (.clk);
    arb_env #(.REAL_ST(1)) b (.clk);
    arb_env #(.DEPTH(64), .DROPS(1)) c (.clk);

    bit a_done = 0, b_done = 0, c_done = 0;

    task automatic a_src(input int st_n, input int st_think, input int rx_n, input int rx_think,
                         input int rx_min, input int rx_max);
        a.g_st.u_st.len_min = STATUS;
        a.g_st.u_st.len_max = STATUS;
        a.g_st.u_st.think = st_think;
        a.g_st.u_st.budget = st_n;
        a.u_rx.len_min = rx_min;
        a.u_rx.len_max = rx_max;
        a.u_rx.think = rx_think;
        a.u_rx.budget = rx_n;
    endtask

    initial begin
        int g;
        repeat (5) @(posedge clk);
        a.rst <= 0;
        repeat (12) @(posedge clk);  // the arbiter starts with one IFG of silence
        a.reset_counts();

        // GEM alone: an exact delayed copy, tx_er included, one-byte frames too.
        a.exact = 1;
        for (int i = 0; i < 200; i++) a.gem_frame($urandom_range(1, 1526), i % 3, a.rand_gap());
        for (int i = 0; i < 30; i++) a.gem_frame($urandom_range(1, 3), i % 2, 12);
        a.gem_frame(9022, 2, 12);
        a.drain();
        a.reset_counts();

        // 10/100: nibbles on txd[3:0], the PL sources want to send but are not allowed to.
        a.st_allowed <= 0;
        a.rx_allowed <= 0;
        @(posedge clk);
        a_src(1, 0, 1, 0, 100, 100);
        for (int i = 0; i < 40; i++) a.gem_frame(2 * $urandom_range(40, 1526), i % 2, 24 + i % 5);
        a.drain();
        if (a.g_st.u_st.grants != 0 || a.u_rx.grants != 0) $fatal(1, "grant in 10/100 mode");
        a.exact = 0;
        a.st_allowed <= 1;
        a.rx_allowed <= 1;
        a.drain();
        if (a.st_out != 1 || a.rx_out != 1) $fatal(1, "held PL frames did not leave");
        a.reset_counts();

        // PL sources alone and always ready: strict priority, no idle cycle beyond the IFG.
        a.rec_order = 1;
        a_src(20, 0, 20, 0, 94, 94);
        a.drain();
        if (a.order != {{20{"S"}}, {20{"R"}}}) $fatal(1, "order %s", a.order);
        if (a.gap_min != 12) $fatal(1, "minimum gap %0d", a.gap_min);
        a.reset_counts();

        // Who wins when a GEM frame starts k cycles around the rise of both requests.
        for (int k = -4; k <= 6; k++) begin
            string want;
            a.order = "";
            repeat (20) @(posedge clk);
            fork
                begin
                    repeat (10 + k) @(posedge clk);
                    a.gem_frame(80, 1, 12);
                end
                begin
                    repeat (10) @(posedge clk);
                    a_src(1, 0, 1, 0, 200, 200);
                end
            join
            a.drain();
            if (a.order != "LSR" && a.order != "SLR") $fatal(1, "k %0d: order %s", k, a.order);
            want = k <= -1 ? "LSR" : k >= 3 ? "SLR" : a.order;
            if (a.order != want) $fatal(1, "k %0d: order %s, expected %s", k, a.order, want);
        end
        a.rec_order = 0;
        a.reset_counts();

        // The same with frames so short that they sit in a single stage of the arbiter. The
        // monitor rejects a grant over any of them.
        for (int len = 1; len <= 4; len++) begin
            for (int k = -10; k <= 14; k++) begin
                a.gem_frame(80, 0, 12 + k + 10);
                a.gem_frame(len, 0, 100);
                a.gem_frame(len, 0, 12);  // waits behind the first status frame
                repeat (80 + 12) @(posedge clk);
                a_src(2, 0, 0, 0, 200, 200);
                a.drain();
            end
        end
        a.reset_counts();

        // GEM saturates the link while a jumbo frame goes out: the whole backlog survives.
        a_src(0, 0, 2, 0, JUMBO, JUMBO);
        repeat (6) @(posedge clk);
        for (int i = 0; i < 40; i++) a.gem_frame(1526, 0, 12);
        repeat (20000) @(posedge clk);
        if (a.rx_out != 1) $fatal(1, "PL frame sent over a GEM backlog");
        a.drain();
        if (a.level_max > JUMBO + 16 || a.level_max < JUMBO * 1500 / 1538)
            $fatal(1, "jumbo backlog %0d", a.level_max);
        if (a.rx_out != 2 || a.gap_min != 12) $fatal(1, "after the jumbo backlog");
        $display("jumbo backlog: %0d words, longest wait %0d cycles", a.level_max, a.max_wait);
        a.reset_counts();

        // Random mix, several framer latencies.
        for (int r = 0; r < 12; r++) begin
            a.g_st.u_st.latency = 1 + r % 3;
            a.u_rx.latency = 1 + r % 4;
            a.allow_toggle = r >= 6 ? 3 : 0;
            a_src(60, 2000 * (r % 3), 60, 300 * (r % 2), 94, r % 3 == 2 ? JUMBO : 1526);
            for (int i = 0; i < 120; i++)
                a.gem_frame($urandom_range(1, 1526), $urandom_range(3) / 3, a.rand_gap());
            if (a.allow_toggle != 0) begin
                while (a.gem_s.size() != 0) @(posedge clk);
                a.allow_toggle = 0;
                @(posedge clk);
                a.st_allowed <= 1;
                a.rx_allowed <= 1;
            end
            while (a.g_st.u_st.budget != 0) @(posedge clk);
            a.drain();
            if (a.st_out != 60 || a.rx_out != 60 || a.gem_out != 120) $fatal(1, "mix totals");
            if (a.max_wait > JUMBO + 12 + 16) $fatal(1, "GEM waited %0d", a.max_wait);
            if (a.level_max > JUMBO + 16) $fatal(1, "backlog %0d", a.level_max);
            a.reset_counts();
        end
        a.g_st.u_st.latency = 1;
        a.u_rx.latency = 1;

        // A source that takes the grant and stays silent does not stop the others.
        a.u_rx.dead = 1;
        a_src(0, 0, 1, 0, 94, 94);
        repeat (3) @(posedge clk);
        for (int i = 0; i < 5; i++) a.gem_frame(100, 0, 12);
        g = a.u_rx.grants;
        repeat (800) @(posedge clk);
        if (a.u_rx.grants - g > 1 || a.gem_out != 5) $fatal(1, "blocked by a silent source");
        a.granted = 0;
        a.u_rx.dead = 0;
        a.drain();
        a_done = 1;
    end

    // The real status framer, together with saturating RX data and GEM traffic.
    initial begin
        repeat (5) @(posedge clk);
        b.rst <= 0;
        repeat (12) @(posedge clk);  // the arbiter starts with one IFG of silence
        b.reset_counts();
        b.u_rx.len_min = 94;
        b.u_rx.len_max = JUMBO;
        b.u_rx.budget = 150;
        b.st_run <= 1;
        for (int i = 0; i < 300; i++) b.gem_frame($urandom_range(68, 1526), 0, b.rand_gap());
        while (b.gem_s.size() != 0 || b.u_rx.budget != 0) @(posedge clk);
        b.st_run <= 0;
        b.drain();
        if (b.rx_out != 150 || b.st_out < 100) $fatal(1, "totals %0d %0d", b.rx_out, b.st_out);
        // Stopping the session at any moment, also in the cycle of the grant.
        b.reset_counts();
        b.st_period <= 40;
        for (int i = 0; i < 400; i++) begin
            b.st_run <= 1;
            repeat ($urandom_range(45, 60)) @(posedge clk);
            b.st_run <= 0;
            repeat (3) @(posedge clk);
            if (b.st_pending) $fatal(1, "pending after run = 0");
            b.gem_frame(64, 0, 12);
            repeat (150) @(posedge clk);
            b.granted = 0;
        end
        b.drain();
        if (b.gem_out != 400 || b.st_out < 50) $fatal(1, "run toggling %0d", b.st_out);
        b_done = 1;
    end

    initial begin
        int total_drops = 0, total_aborts = 0;
        repeat (5) @(posedge clk);
        c.rst <= 0;
        repeat (12) @(posedge clk);  // the arbiter starts with one IFG of silence
        c.reset_counts();

        // Frames shorter than the FIFO are dropped whole or not at all.
        for (int r = 0; r < 20; r++) begin
            c.u_rx.len_min = 300;
            c.u_rx.len_max = 600;
            c.u_rx.budget = 3;
            repeat (8) @(posedge clk);
            for (int i = 0; i < 40; i++) c.gem_frame($urandom_range(1, 62), $urandom_range(1), 12);
            c.drain();
            if (c.aborted != 0) $fatal(1, "short frame truncated");
            total_drops += c.gem_in - c.gem_out;
            c.reset_counts();
        end
        if (total_drops == 0) $fatal(1, "no overflow in the short frame test");

        // Longer ones may be cut, but then they end with tx_er.
        for (int r = 0; r < 60; r++) begin
            c.g_st.u_st.budget = 10;
            c.g_st.u_st.think = 500;
            c.u_rx.len_min = 94;
            c.u_rx.len_max = 250;
            c.u_rx.budget = 20;
            for (int i = 0; i < 60; i++)
                c.gem_frame($urandom_range(1, 200), $urandom_range(1),
                            12 + ($urandom_range(2) == 0 ? $urandom_range(200) : 0));
            while (c.g_st.u_st.budget != 0) @(posedge clk);
            c.drain();
            total_aborts += c.aborted;
            c.reset_counts();
            // An abort is over once the line is quiet: nothing may be lost any more.
            for (int i = 0; i < 3; i++) c.gem_frame(40, 0, 100);
            c.drain();
            if (c.gem_out != 3) $fatal(1, "no recovery after an overflow: %0d of 3", c.gem_out);
            c.reset_counts();
        end
        // The reader fetches the first word of a long frame around the cycle of the overflow.
        for (int len = 60; len < 140; len++) begin
            c.u_rx.len_min = len;
            c.u_rx.len_max = len;
            c.u_rx.budget = 1;
            repeat (4) @(posedge clk);
            c.gem_frame(2, 0, 12);
            c.gem_frame(100, 0, 12);
            c.drain();
            c.reset_counts();
        end
        if (total_aborts == 0) $fatal(1, "abort path not exercised");
        $display("small FIFO: %0d whole drops, %0d aborts", total_drops, total_aborts);
        c_done = 1;
    end

    initial begin
        wait (a_done && b_done && c_done);
        $display("PASS tb_gmii_arb");
        $finish;
    end
    initial #100ms $fatal(1, "timeout %0d %0d %0d", a_done, b_done, c_done);
endmodule
