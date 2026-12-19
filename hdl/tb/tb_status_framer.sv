// SPDX-License-Identifier: BSD-2-Clause
// pd_status_framer and pd_crc32: every frame is parsed byte by byte and compared with values that
// were recorded independently in the cycle of go; period, handshake, run and reset behaviour.
`timescale 1ns / 1ps
module tb_status_framer;
    localparam int FRAME_LEN = 8 + 14 + 20 + 8 + 64 + 4;

    logic clk = 0;
    always #4 clk = ~clk;

    logic rst = 1, run = 0, go = 0;
    logic [31:0] period = 300, capacity = 262144;
    pd_pkg::net_cfg_t cfg;
    pd_pkg::tx_in_stats_t in_stats;
    pd_pkg::tx_out_stats_t out_stats;
    logic pending, busy, tx_en;
    logic [7:0] txd;

    pd_status_framer dut (.*);

    // Bit-serial reference CRC: MSB-first register fed with reflected bytes.
    function automatic logic [31:0] ref_fcs(
        input byte unsigned b[$], input int from, input int to);
        logic [31:0] c = '1;
        logic [31:0] r;
        for (int i = from; i < to; i++) begin
            for (int k = 0; k < 8; k++) begin
                c = (c[31] != b[i][k]) ? ({c[30:0], 1'b0} ^ 32'h04C1_1DB7) : {c[30:0], 1'b0};
            end
        end
        for (int k = 0; k < 32; k++) r[k] = ~c[31-k];
        return r;
    endfunction

    logic [31:0] crc_in, crc_out;
    logic [7:0] crc_d;
    pd_crc32 u_crc (.crc_in, .data(crc_d), .crc_out);

    task automatic test_crc;
        byte unsigned b[$];
        logic [31:0] c = '1;
        for (int i = 0; i < 9; i++) b.push_back(8'("1") + 8'(i));
        foreach (b[i]) begin
            crc_in = c;
            crc_d  = b[i];
            #1 c = crc_out;
        end
        // The published check value of CRC-32 for "123456789".
        if (~c != 32'hCBF4_3926 || ref_fcs(b, 0, 9) != 32'hCBF4_3926) $fatal(1, "CRC check value");
        for (int n = 0; n < 200; n++) begin
            b.delete();
            c = '1;
            repeat ($urandom_range(1, 80)) b.push_back(8'($urandom));
            foreach (b[i]) begin
                crc_in = c;
                crc_d  = b[i];
                #1 c = crc_out;
            end
            if (~c != ref_fcs(b, 0, b.size())) $fatal(1, "CRC of a random block");
            c = ~c;
            for (int i = 0; i < 4; i++) b.push_back(c[8*i+:8]);
            c = '1;
            foreach (b[i]) begin
                crc_in = c;
                crc_d  = b[i];
                #1 c = crc_out;
            end
            if (c != 32'hDEBB_20E3) $fatal(1, "CRC residue");
        end
    endtask

    // What the counters and the configuration were in the cycle of go.
    typedef struct {
        logic [63:0] v[12];
        pd_pkg::net_cfg_t cfg;
        logic [31:0] seq;
        longint at;
    } exp_t;
    exp_t exp_q[$];
    logic [31:0] seq_ref = 0;

    // The counters change in every cycle, so a torn snapshot cannot go unnoticed.
    always @(posedge clk) begin
        in_stats  <= {$urandom, $urandom, $urandom, $urandom, $urandom,
                      $urandom, $urandom, $urandom, $urandom, $urandom};
        out_stats <= {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, 1'($urandom)};
        capacity  <= $urandom;
    end

    longint cycle = 0;
    longint pend_at[$];  // cycles in which pending rose
    logic pending_d = 0, tx_en_d = 0, accept_d = 0;
    byte unsigned rx[$];
    int frames = 0;
    longint start_at;

    function automatic void chk(
        input string what, input logic [63:0] got, input logic [63:0] want);
        if (got !== want) $fatal(1, "frame %0d: %s is %h, expected %h", frames, what, got, want);
    endfunction

    function automatic logic [63:0] be(input int at, input int n);
        logic [63:0] v = 0;
        for (int i = 0; i < n; i++) v = {v[55:0], rx[at+i]};
        return v;
    endfunction

    function automatic logic [63:0] le(input int at, input int n);
        logic [63:0] v = 0;
        for (int i = n - 1; i >= 0; i--) v = {v[55:0], rx[at+i]};
        return v;
    endfunction

    task automatic check_frame;
        exp_t e;
        int unsigned sum = 0;
        if (exp_q.size() == 0) $fatal(1, "frame without go");
        e = exp_q.pop_front();
        chk("length", 64'(rx.size()), FRAME_LEN);
        chk("first byte cycle", start_at, e.at + 1);
        chk("preamble", be(0, 8), 64'h5555_5555_5555_55D5);
        chk("dst mac", be(8, 6), 64'(e.cfg.host_mac));
        chk("src mac", be(14, 6), 64'(e.cfg.local_mac));
        chk("ethertype", be(20, 2), 64'h0800);
        chk("version, ihl, tos", be(22, 2), 64'h4500);
        chk("ip length", be(24, 2), 92);
        chk("ip id", be(26, 2), 64'(e.seq[15:0]));
        chk("ip flags", be(28, 2), 64'h4000);
        chk("ttl, protocol", be(30, 2), 64'h4011);
        for (int i = 22; i < 42; i += 2) sum += 32'(be(i, 2));
        while (sum > 32'hFFFF) sum = (sum >> 16) + (sum & 32'hFFFF);
        chk("ip header sum", 64'(sum), 64'hFFFF);
        chk("src ip", be(34, 4), 64'(e.cfg.local_ip));
        chk("dst ip", be(38, 4), 64'(e.cfg.host_ip));
        chk("src port", be(42, 2), 64'(e.cfg.local_port));
        chk("dst port", be(44, 2), 64'(e.cfg.host_port));
        chk("udp length", be(46, 2), 72);
        chk("udp checksum", be(48, 2), 0);
        chk("magic", be(50, 4), 64'h494E_5331);  // "INS1"
        chk("seq", le(54, 4), 64'(e.seq));
        chk("consumed", le(58, 8), e.v[0]);
        chk("received", le(66, 8), e.v[1]);
        chk("fill", le(74, 4), e.v[2]);
        chk("underflows", le(78, 4), e.v[3]);
        chk("gaps", le(82, 4), e.v[4]);
        chk("late", le(86, 4), e.v[5]);
        chk("drops", le(90, 4), e.v[6]);
        chk("bad", le(94, 4), e.v[7]);
        chk("capacity", le(98, 4), e.v[8]);
        chk("state", le(102, 4), e.v[9]);
        chk("underflow_samples", le(106, 8), e.v[10]);
        chk("fcs", le(114, 4), 64'(ref_fcs(rx, 8, 114)));
        frames++;
    endtask

    int dump_fd = 0;

    always @(posedge clk) begin
        cycle <= cycle + 1;
        pending_d <= pending;
        tx_en_d <= tx_en;
        accept_d <= go && pending && !rst;
        if (!rst) begin
            if ($isunknown({pending, busy, tx_en})) $fatal(1, "unknown outputs");
            if (pending && !pending_d) pend_at.push_back(cycle);
            if (pending && tx_en) $fatal(1, "pending inside a frame");
            if (accept_d && !tx_en) $fatal(1, "no byte right after go");
            if (busy !== (tx_en || (go && pending))) $fatal(1, "busy");
            if (pending_d && !pending && !accept_d && run_d) $fatal(1, "pending lost without go");
            if (go && pending) begin
                exp_t e;
                e.cfg = cfg_sent;
                e.seq = seq_ref;
                e.at = cycle;
                e.v[0] = out_stats.consumed;
                e.v[1] = in_stats.received;
                e.v[2] = 64'(out_stats.fill);
                e.v[3] = 64'(out_stats.underflows);
                e.v[4] = 64'(in_stats.gaps);
                e.v[5] = 64'(in_stats.late);
                e.v[6] = 64'(in_stats.drops);
                e.v[7] = 64'(in_stats.bad);
                e.v[8] = 64'(capacity);
                e.v[9] = 64'(out_stats.running);
                e.v[10] = out_stats.underflow_samples;
                exp_q.push_back(e);
                seq_ref = seq_ref + 1;
            end
            if (!run) seq_ref = 0;
            if (tx_en) begin
                if (!tx_en_d) start_at = cycle;
                rx.push_back(txd);
            end else if (rx.size() != 0) begin
                check_frame();
                if (dump_fd != 0) begin
                    foreach (rx[i]) $fwrite(dump_fd, "%02x", rx[i]);
                    $fwrite(dump_fd, "\n");
                end
                rx.delete();
            end
        end
    end

    logic run_d = 0;
    pd_pkg::net_cfg_t cfg_sent;  // cfg that belongs to the prepared frame
    always @(posedge clk) begin
        run_d <= run;
        if (run) cfg_sent <= cfg;
    end

    // Arbiter model: go after a delay, or never while go_hold.
    int go_max = 0;
    logic go_hold = 0;
    int go_wait = 0;
    always @(posedge clk) begin
        go <= 1'b0;
        if (pending && !go && !go_hold) begin
            if (go_wait == 0) begin
                go <= 1'b1;
                go_wait <= $urandom_range(go_max);
            end else begin
                go_wait <= go_wait - 1;
            end
        end
    end

    task automatic new_cfg;
        cfg <= {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
    endtask

    task automatic settle;
        run <= 0;
        repeat (FRAME_LEN + 10) @(posedge clk);
        if (busy || pending || exp_q.size() != 0 || rx.size() != 0)
            $fatal(1, "not idle after run = 0");
        pend_at.delete();
    endtask

    task automatic restart(input int p, input int gap);
        period <= p;
        new_cfg();
        go_max = gap;
        @(posedge clk) run <= 1;
    endtask

    initial begin
        string path;
        int n;
        longint t0;
        if ($value$plusargs("dump=%s", path)) dump_fd = $fopen(path, "w");
        test_crc();
        repeat (5) @(posedge clk);
        rst <= 0;
        repeat (1000) @(posedge clk);
        if (frames != 0 || pend_at.size() != 0) $fatal(1, "activity with run = 0");

        // Exact period, first frame one period after run.
        restart(400, 0);
        @(posedge clk) t0 = cycle;
        repeat (400 * 50) @(posedge clk);
        if (pend_at.size() < 48) $fatal(1, "too few frames: %0d", pend_at.size());
        if (pend_at[0] - t0 < 400 || pend_at[0] - t0 > 415)
            $fatal(1, "first frame %0d", pend_at[0] - t0);
        for (int i = 1; i < pend_at.size(); i++) begin
            if (pend_at[i] - pend_at[i-1] != 400)
                $fatal(1, "period %0d", pend_at[i] - pend_at[i-1]);
        end
        settle();

        // Many addresses, so that the carries of the header checksum are exercised.
        for (int i = 0; i < 300; i++) begin
            restart(20 + $urandom_range(300), i % 40);
            if (i % 3 == 0) cfg <= {224{1'b1}};
            if (i % 3 == 1) cfg <= '0;
            repeat (600) @(posedge clk);
            settle();
        end

        // The line is busy for many periods: one frame then, with the next seq and fresh counters.
        restart(200, 0);
        repeat (1000) @(posedge clk);
        go_hold <= 1;
        repeat (3000) @(posedge clk);
        n = frames;
        go_hold <= 0;
        // The held frame, the one that became due meanwhile and the regular ones; no burst.
        repeat (1000) @(posedge clk);
        if (frames - n > 7) $fatal(1, "burst after a busy line");
        settle();

        // Period shorter than a frame: back to back, the line is still released in between.
        restart(1, 0);
        n = frames;
        repeat (FRAME_LEN * 50) @(posedge clk);
        if (frames - n < 40) $fatal(1, "too slow with period 1");
        settle();

        // run falls at every phase of a frame and of its preparation, and rises again at once.
        for (int i = 0; i < 300; i++) begin
            run <= 0;
            repeat ($urandom_range(1, 3)) @(posedge clk);
            new_cfg();
            go_max = $urandom_range(6);
            period <= 30;
            run <= 1;
            repeat (30 + i) @(posedge clk);
        end
        settle();

        // Reset in the middle of a frame.
        restart(100, 0);
        wait (tx_en);
        repeat (20) @(posedge clk);
        rst <= 1;
        @(posedge clk);
        @(posedge clk);
        if (tx_en || pending) $fatal(1, "active in reset");
        rx.delete();
        exp_q.delete();
        seq_ref = 0;
        rst <= 0;
        n = frames;
        repeat (1000) @(posedge clk);
        if (frames - n < 5) $fatal(1, "no frames after reset");
        settle();

        if (dump_fd != 0) $fclose(dump_fd);
        $display("PASS tb_status_framer (%0d frames)", frames);
        $finish;
    end
    initial #20ms $fatal(1, "timeout");
endmodule
