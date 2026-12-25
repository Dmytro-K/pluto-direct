// SPDX-License-Identifier: BSD-2-Clause
// pd_regs with pd_axil_slave: the whole register map against a model under random traffic with
// random channel delays, freezing while enabled, self-clearing bits, snapshot_done semantics.
`timescale 1ns / 1ps
module tb_regs;
    import pd_pkg::*;

    localparam int RX_DEPTH = 2048;

    logic clk = 0;
    always #5ns clk = ~clk;
    logic rst = 1;

    logic [11:0] s_axi_awaddr = 0, s_axi_araddr = 0;
    logic s_axi_awvalid = 0, s_axi_awready, s_axi_wvalid = 0, s_axi_wready;
    logic [31:0] s_axi_wdata = 0, s_axi_rdata;
    logic [3:0] s_axi_wstrb = 0;
    logic [1:0] s_axi_bresp, s_axi_rresp;
    logic s_axi_bvalid, s_axi_bready = 0, s_axi_arvalid = 0, s_axi_arready;
    logic s_axi_rvalid, s_axi_rready = 0;

    logic [1:0] speed_mode = 0;
    logic rx_enable, rx_link_up, rx_snapshot, rx_clear;
    net_cfg_t rx_cfg, tx_cfg;
    logic [13:0] rx_payload_len;
    logic [1:0] rx_decim_log2, tx_interp_log2;
    logic rx_armed = 0, rx_streaming = 0, rx_snapshot_done = 0;
    logic [63:0] rx_datagrams = 64'h1122_3344_5566_7788, rx_bytes = 64'h0000_0001_0000_0002;
    logic [63:0] rx_overflows = '1, rx_linux_frames = 64'h0123_4567_89AB_CDEF;
    logic [63:0] rx_linux_drops = 64'h8000_0000_0000_0001;
    logic [31:0] rx_fifo_hwm = 32'hCAFE;
    logic tx_enable, tx_link_up, tx_snapshot, tx_two_ch, tx_ch_sel;
    fmt_t tx_format, rx_codec;
    logic [1:0] rx_codec_ch;
    logic [31:0] tx_start_level, tx_status_period;
    logic tx_armed = 0, tx_running = 0, tx_snapshot_done = 0;
    tx_in_stats_t tx_in_stats = '{
        datagrams: 64'hA1A2_A3A4_A5A6_A7A8, bytes: 64'hB1B2_B3B4_B5B6_B7B8,
        received: 64'hC1C2_C3C4_C5C6_C7C8, gaps: 32'h6000_0001, late: 32'h6000_0002,
        drops: 32'h6000_0003, bad: 32'h6000_0004};
    tx_out_stats_t tx_out_stats = '{
        consumed: 64'hD1D2_D3D4_D5D6_D7D8, fill: 32'h7000_0001, underflows: 32'h7000_0002,
        underflow_samples: 64'hE1E2_E3E4_E5E6_E7E8, running: 1'b1};

    pd_regs #(.RX_FIFO_DEPTH(RX_DEPTH), .TX_FIFO_BYTES(262144)) dut (.*);

    // ------------------------------------------------------------ owners of the snapshot flags
    // As slow to drop the flag as the mask in pd_regs allows
    int rx_snaps = 0, tx_snaps = 0, rx_clears = 0;
    logic [1:0] rx_snap_q = 0, tx_snap_q = 0;
    int rx_snap_t = 0, tx_snap_t = 0;
    always @(posedge clk) begin
        rx_snap_q <= {rx_snap_q[0], rx_snapshot && !rst};
        tx_snap_q <= {tx_snap_q[0], tx_snapshot && !rst};
        if (rx_snapshot) rx_snaps++;
        if (tx_snapshot) tx_snaps++;
        if (rx_clear) rx_clears++;
        if (rx_snap_q[1]) begin
            rx_snapshot_done <= 0;
            rx_snap_t <= 60;
        end else if (rx_snap_t != 0) begin
            rx_snap_t <= rx_snap_t - 1;
            if (rx_snap_t == 1) rx_snapshot_done <= 1;
        end
        if (tx_snap_q[1]) begin
            tx_snapshot_done <= 0;
            tx_snap_t <= 60;
        end else if (tx_snap_t != 0) begin
            tx_snap_t <= tx_snap_t - 1;
            if (tx_snap_t == 1) tx_snapshot_done <= 1;
        end
    end

    // ------------------------------------------------------------ protocol rules
    logic b_wait = 0, r_wait = 0;
    logic [31:0] r_data_q = 0;
    int aw_n = 0, w_n = 0, b_n = 0, ar_n = 0, r_n = 0;
    always @(posedge clk) if (!rst) begin
        if (b_wait && !s_axi_bvalid) $fatal(1, "bvalid dropped before bready");
        if (r_wait && (!s_axi_rvalid || s_axi_rdata != r_data_q)) $fatal(1, "R not stable");
        b_wait   <= s_axi_bvalid && !s_axi_bready;
        r_wait   <= s_axi_rvalid && !s_axi_rready;
        r_data_q <= s_axi_rdata;
        if (s_axi_bvalid && s_axi_bresp != 0) $fatal(1, "bresp");
        if (s_axi_rvalid && s_axi_rresp != 0) $fatal(1, "rresp");
        if (s_axi_bvalid && !(b_n < aw_n && b_n < w_n)) $fatal(1, "B before AW and W");
        if (s_axi_rvalid && !(r_n < ar_n)) $fatal(1, "R before AR");
        if (s_axi_awvalid && s_axi_awready) aw_n++;
        if (s_axi_wvalid && s_axi_wready) w_n++;
        if (s_axi_bvalid && s_axi_bready) b_n++;
        if (s_axi_arvalid && s_axi_arready) ar_n++;
        if (s_axi_rvalid && s_axi_rready) r_n++;
    end

    // ------------------------------------------------------------ AXI master
    // Drives 1 ns after the clock, so that consecutive tasks never race for a signal
    int max_wait = 0;

    task automatic clks(int n);
        repeat (n) begin
            @(posedge clk);
            #1ns;
        end
    endtask

    task automatic idle_for_a_while();
        clks($urandom_range(max_wait));
    endtask

    task automatic send_aw(logic [11:0] addr);
        logic ok;
        idle_for_a_while();
        s_axi_awaddr  = addr;
        s_axi_awvalid = 1;
        do begin
            @(posedge clk) ok = s_axi_awready;
            #1ns;
        end while (!ok);
        s_axi_awvalid = 0;
        s_axi_awaddr  = 'x;
    endtask

    task automatic send_w(logic [31:0] data, logic [3:0] strb);
        logic ok;
        idle_for_a_while();
        s_axi_wdata  = data;
        s_axi_wstrb  = strb;
        s_axi_wvalid = 1;
        do begin
            @(posedge clk) ok = s_axi_wready;
            #1ns;
        end while (!ok);
        s_axi_wvalid = 0;
        s_axi_wdata  = 'x;
        s_axi_wstrb  = 'x;
    endtask

    task automatic take_b();
        logic ok;
        idle_for_a_while();
        s_axi_bready = 1;
        do begin
            @(posedge clk) ok = s_axi_bvalid;
            #1ns;
        end while (!ok);
        s_axi_bready = 0;
    endtask

    task automatic wr(logic [11:0] addr, logic [31:0] data, logic [3:0] strb = 4'hF);
        fork
            send_aw(addr);
            send_w(data, strb);
            take_b();
        join
    endtask

    task automatic send_ar(logic [11:0] addr);
        logic ok;
        idle_for_a_while();
        s_axi_araddr  = addr;
        s_axi_arvalid = 1;
        do begin
            @(posedge clk) ok = s_axi_arready;
            #1ns;
        end while (!ok);
        s_axi_arvalid = 0;
        s_axi_araddr  = 'x;
    endtask

    logic [31:0] r_got;
    task automatic take_r();
        logic ok;
        idle_for_a_while();
        s_axi_rready = 1;
        do begin
            @(posedge clk) ok = s_axi_rvalid;
            r_got = s_axi_rdata;
            #1ns;
        end while (!ok);
        s_axi_rready = 0;
    endtask

    task automatic rd(logic [11:0] addr, output logic [31:0] data);
        fork
            send_ar(addr);
            take_r();
        join
        data = r_got;
    endtask

    task automatic expect_rd(logic [11:0] addr, logic [31:0] want, string what = "");
        logic [31:0] got;
        rd(addr, got);
        if (got !== want) $fatal(1, "%s 0x%03x: got %08x, expected %08x", what, addr, got, want);
    endtask

    // ------------------------------------------------------------ model
    logic [31:0] value[1024];
    logic [31:0] mask[1024];  // writable bits

    function automatic void model_init();
        for (int i = 0; i < 1024; i++) begin
            value[i] = 0;
            mask[i]  = 0;
        end
        value['h000/4] = 32'h4C50_5149;
        value['h004/4] = 32'h0001_0002;
        value['h06C/4] = RX_DEPTH;
        value['h070/4] = 32'h0000_031F;
        value['h134/4] = 32'd262144;
        // writable
        mask['h008/4] = 32'h3;
        foreach (mask[i]) if (i inside {'h010/4, 'h018/4, 'h020/4, 'h024/4, 'h028/4}) mask[i] = '1;
        mask['h014/4] = 32'hFFFF;
        mask['h01C/4] = 32'hFFFF;
        mask['h02C/4] = 32'h3FFF;
        mask['h074/4] = 32'h3;
        mask['h078/4] = 32'h37;
        mask['h100/4] = 32'h3;
        foreach (mask[i])
            if (i inside {'h108/4, 'h110/4, 'h118/4, 'h11C/4, 'h120/4, 'h12C/4, 'h130/4})
                mask[i] = '1;
        mask['h10C/4] = 32'hFFFF;
        mask['h114/4] = 32'hFFFF;
        mask['h124/4] = 32'h37;
        mask['h128/4] = 32'h3;
        value['h028/4] = 32'd30432 << 16;
        value['h02C/4] = 32'd1440;
        value['h120/4] = 32'd30434 << 16;
        value['h12C/4] = 32'd131072;
        value['h130/4] = 32'd25000;
        // counters
        {value['h044/4], value['h040/4]} = rx_datagrams;
        {value['h04C/4], value['h048/4]} = rx_bytes;
        {value['h054/4], value['h050/4]} = rx_overflows;
        {value['h05C/4], value['h058/4]} = rx_linux_frames;
        {value['h064/4], value['h060/4]} = rx_linux_drops;
        value['h068/4] = rx_fifo_hwm;
        {value['h144/4], value['h140/4]} = tx_in_stats.datagrams;
        {value['h14C/4], value['h148/4]} = tx_in_stats.bytes;
        {value['h154/4], value['h150/4]} = tx_out_stats.consumed;
        {value['h15C/4], value['h158/4]} = tx_in_stats.received;
        value['h160/4] = tx_out_stats.underflows;
        value['h164/4] = tx_in_stats.gaps;
        value['h168/4] = tx_in_stats.late;
        value['h16C/4] = tx_in_stats.drops;
        value['h170/4] = tx_in_stats.bad;
        value['h174/4] = tx_out_stats.fill;
        {value['h17C/4], value['h178/4]} = tx_out_stats.underflow_samples;
    endfunction

    function automatic void model_write(int a, logic [31:0] data, logic [3:0] strb);
        logic [31:0] m;
        m = mask[a] & {{8{strb[3]}}, {8{strb[2]}}, {8{strb[1]}}, {8{strb[0]}}};
        if (value['h008/4][0] && (a inside {['h010/4 : 'h02C/4], 'h074/4, 'h078/4})) return;
        if (value['h100/4][0] && (a inside {['h108/4 : 'h130/4]})) return;
        value[a] = (value[a] & ~m) | (data & m);
    endfunction

    task automatic check_outputs();
        net_cfg_t r, t;
        r = '{host_mac: {value['h014/4][15:0], value['h010/4]},
              local_mac: {value['h01C/4][15:0], value['h018/4]},
              host_ip: value['h024/4], local_ip: value['h020/4],
              host_port: value['h028/4][15:0], local_port: value['h028/4][31:16]};
        t = '{host_mac: {value['h10C/4][15:0], value['h108/4]},
              local_mac: {value['h114/4][15:0], value['h110/4]},
              host_ip: value['h118/4], local_ip: value['h11C/4],
              host_port: value['h120/4][15:0], local_port: value['h120/4][31:16]};
        if (rx_cfg !== r) $fatal(1, "rx_cfg %h, expected %h", rx_cfg, r);
        if (tx_cfg !== t) $fatal(1, "tx_cfg %h, expected %h", tx_cfg, t);
        if ({rx_link_up, rx_enable} !== value['h008/4][1:0]
            || {tx_link_up, tx_enable} !== value['h100/4][1:0]
            || rx_payload_len !== value['h02C/4][13:0]
            || rx_decim_log2 !== value['h074/4][1:0]
            || {rx_codec_ch, 1'b0, rx_codec} !== value['h078/4][5:0]
            || {tx_ch_sel, tx_two_ch, 1'b0, tx_format} !== value['h124/4][5:0]
            || tx_interp_log2 !== value['h128/4][1:0]
            || tx_start_level !== value['h12C/4]
            || tx_status_period !== value['h130/4]) $fatal(1, "configuration outputs");
    endtask

    function automatic int pick_addr();
        case ($urandom_range(9))
            0:       return $urandom_range(1023);
            1, 2, 3: return 'h100/4 + $urandom_range(31);
            4, 5:    return $urandom_range(1) ? 'h008/4 : 'h100/4;
            default: return $urandom_range(31);
        endcase
    endfunction

    logic [31:0] got;
    int n_rx, n_tx, n_cl;

    initial begin
        model_init();
        clks(5);
        if (s_axi_awready || s_axi_wready || s_axi_arready || s_axi_bvalid || s_axi_rvalid)
            $fatal(1, "active in reset");
        #1ns rst = 0;
        clks(3);

        // Reset values of the whole window, unmapped words included
        for (int i = 0; i < 1024; i++) expect_rd(12'(4 * i), value[i], "reset value");
        check_outputs();

        // Random writes and reads. Status registers are checked separately, snapshot and clear
        // bits only must not stick.
        for (int n = 0; n < 12000; n++) begin
            int a;
            logic [31:0] data;
            logic [3:0] strb;
            if (n % 500 == 0) max_wait = (n / 500) % 3 == 0 ? 0 : (n / 500) % 3 * 3;
            a = pick_addr();
            data = $urandom;
            strb = $urandom_range(2) == 0 ? 4'($urandom) : 4'hF;
            if ($urandom_range(1) == 0) begin
                wr(12'(4 * a) | 12'($urandom_range(3)), data, strb);
                model_write(a, data, strb);
                check_outputs();
            end
            if (a != 'h00C/4 && a != 'h104/4) expect_rd(12'(4 * a), value[a], "random");
        end

        // Independent read and write streams, writes back to back
        max_wait = 0;
        wr(12'h008, 0);
        wr(12'h100, 0);
        fork
            for (int i = 0; i < 2000; i++) send_aw(i % 2 == 0 ? 12'h020 : 12'h118);
            for (int i = 0; i < 2000; i++) send_w(i, 4'hF);
            repeat (2000) begin
                max_wait = $urandom_range(1) * 4;
                take_b();
            end
            repeat (1500) expect_rd(12'h000, 32'h4C50_5149, "parallel");
        join
        max_wait = 0;
        expect_rd(12'h020, 1998, "stream");
        expect_rd(12'h118, 1999, "stream");

        // Addresses accepted ahead of a slow R channel: no answer is overwritten or repeated
        fork
            for (int i = 0; i < 600; i++) send_ar(12'(32'h140 + 4 * (i % 16)));
            for (int i = 0; i < 600; i++) begin
                max_wait = i % 4 == 0 ? 6 : 0;
                take_r();
                if (r_got !== value['h140/4 + i % 16])
                    $fatal(1, "read %0d: got %08x, expected %08x", i, r_got,
                           value['h140/4 + i % 16]);
            end
        join
        max_wait = 0;
        if (aw_n != b_n || w_n != b_n || ar_n != r_n) $fatal(1, "lost responses");

        // Status
        for (int i = 0; i < 16; i++) begin
            {rx_streaming, rx_armed, tx_running, tx_armed} = 4'(i);
            speed_mode = i[1:0];
            clks(4);
            rd(12'h00C, got);
            if (got[2:0] != {i[1:0] == 2'b10, i[3], i[2]} || got[31:4] != 0)
                $fatal(1, "STATUS %h", got);
            rd(12'h104, got);
            if (got[2:0] != {i[1:0] == 2'b10, i[1], i[0]} || got[31:4] != 0)
                $fatal(1, "TX_STATUS %h", got);
        end

        // One pulse per written 1, a snapshot never shows the previous done
        clks(100);
        for (int i = 0; i < 60; i++) begin
            logic [11:0] ctrl;
            ctrl = i % 2 == 0 ? 12'h008 : 12'h100;
            max_wait = i % 5;
            n_rx = rx_snaps;
            n_tx = tx_snaps;
            n_cl = rx_clears;
            // clear alone, then snapshot with and without clear
            wr(ctrl, 32'h9);
            clks(5);
            if (rx_snaps != n_rx || tx_snaps != n_tx || rx_clears - n_cl != 1 - i % 2)
                $fatal(1, "clear pulse");
            n_cl = rx_clears;
            wr(ctrl, i % 4 < 2 ? 32'hD : 32'h5);
            rd(ctrl + 4, got);
            if (got[3]) $fatal(1, "stale snapshot_done, 0x%03x", ctrl + 4);
            expect_rd(ctrl, 32'h1, "self-clearing");
            do rd(ctrl + 4, got); while (!got[3]);
            if (rx_snaps - n_rx != 1 - i % 2 || rx_clears - n_cl != int'(i % 4 == 0)
                || tx_snaps - n_tx != i % 2) $fatal(1, "snapshot/clear pulses");
            wr(ctrl, 32'h4, 4'hE);  // strobe of the CTRL byte is off
            clks(5);
            if (rx_snaps + tx_snaps != n_rx + n_tx + 1) $fatal(1, "pulse without a strobe");
            expect_rd(ctrl, 32'h1, "strobe");
        end

        // Reset in the middle of a transaction
        max_wait = 0;
        s_axi_awvalid = 1;
        s_axi_awaddr  = 12'h020;
        clks(3);
        s_axi_awvalid = 0;
        rst = 1;
        clks(3);
        aw_n = 0; w_n = 0; b_n = 0; ar_n = 0; r_n = 0;
        #1ns rst = 0;
        model_init();
        wr(12'h024, 32'h0A0B_0C0D);
        expect_rd(12'h020, 0, "after reset");
        expect_rd(12'h024, 32'h0A0B_0C0D, "after reset");
        expect_rd(12'h008, 0, "after reset");

        $display("PASS tb_regs");
        $finish;
    end
    initial #20ms $fatal(1, "timeout");
endmodule
