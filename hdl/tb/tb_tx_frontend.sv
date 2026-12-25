// SPDX-License-Identifier: BSD-2-Clause
// pd_tx_frontend between real FIFOs and the real ADI util_rfifo. The stream is made by a packer
// written from the format table, the expected output is the list of samples put through a second
// interpolator. Every DAC sample is compared, at the request port and behind util_rfifo.
`timescale 1ns / 1ps
module tb_tx_frontend;
    import pd_pkg::*;
    import adlns_ref_pkg::*;

    localparam int FIFO_AW = 15;
    localparam int START_TIMEOUT = 3000;

    typedef logic [3:0][15:0] rails_t;

    logic clk = 0, w_clk = 0, dout_clk = 0;
    always #8 clk = ~clk;
    always #4.001 w_clk = ~w_clk;
    initial begin
        #1;
        forever #2 dout_clk = ~dout_clk;
    end

    logic rst = 1, direct = 0, run = 0, two_ch = 0, ch_sel = 0;
    fmt_t format = FMT_CS16;
    logic [1:0] interp_log2 = 0;
    logic [FIFO_AW:0] start_level = 0;
    logic fifo_valid, fifo_ready, desc_valid, desc_ready;
    logic [63:0] fifo_data;
    logic [FIFO_AW:0] fifo_level, w_level;
    tx_desc_t desc_data, dw_data;
    logic dac_req, dac_rsp_valid;
    rails_t dac_rsp_data, upack_rd_data;
    logic upack_rd_en, upack_rd_valid = 0;
    tx_out_stats_t stats;

    logic w_en = 0, dw_en = 0;
    logic [63:0] w_data;

    pd_afifo #(.WIDTH(64), .DEPTH(1 << FIFO_AW)) u_fifo (
        .w_clk(w_clk), .w_en(w_en), .w_data(w_data), .w_full(), .w_level(w_level),
        .r_clk(clk), .r_ready(fifo_ready), .r_valid(fifo_valid), .r_data(fifo_data),
        .r_level(fifo_level));
    pd_afifo #(.WIDTH($bits(tx_desc_t)), .DEPTH(1024)) u_desc (
        .w_clk(w_clk), .w_en(dw_en), .w_data(dw_data), .w_full(), .w_level(),
        .r_clk(clk), .r_ready(desc_ready), .r_valid(desc_valid), .r_data(desc_data), .r_level());

    pd_tx_frontend #(.FIFO_AW(FIFO_AW), .START_TIMEOUT(START_TIMEOUT)) dut (.*);

    // DAC: one sample per div clocks of dout_clk; div = 4 takes one sample in every clk
    int div = 4, div_n = 0;
    logic dout_valid = 0, dout_valid_out, dout_rst = 1;
    rails_t dout;
    always @(posedge dout_clk) begin
        div_n      <= (div_n + 1 >= div) ? 0 : div_n + 1;
        dout_valid <= div_n == 0 && !dout_rst;
    end

    util_rfifo #(
        .NUM_OF_CHANNELS(4), .DIN_DATA_WIDTH(16), .DOUT_DATA_WIDTH(16), .DIN_ADDRESS_WIDTH(4)
    ) u_rfifo (
        .din_rstn(!rst), .din_clk(clk),
        .din_enable_0(), .din_enable_1(), .din_enable_2(), .din_enable_3(),
        .din_enable_4(), .din_enable_5(), .din_enable_6(), .din_enable_7(),
        .din_valid_0(dac_req), .din_valid_1(), .din_valid_2(), .din_valid_3(),
        .din_valid_4(), .din_valid_5(), .din_valid_6(), .din_valid_7(),
        .din_valid_in_0(dac_rsp_valid), .din_valid_in_1(dac_rsp_valid),
        .din_valid_in_2(dac_rsp_valid), .din_valid_in_3(dac_rsp_valid),
        .din_valid_in_4(1'b0), .din_valid_in_5(1'b0), .din_valid_in_6(1'b0), .din_valid_in_7(1'b0),
        .din_data_0(dac_rsp_data[0]), .din_data_1(dac_rsp_data[1]),
        .din_data_2(dac_rsp_data[2]), .din_data_3(dac_rsp_data[3]),
        .din_data_4('0), .din_data_5('0), .din_data_6('0), .din_data_7('0),
        .din_unf(1'b0),
        .dout_rst(dout_rst), .dout_clk(dout_clk),
        .dout_enable_0(1'b1), .dout_enable_1(1'b1), .dout_enable_2(1'b1), .dout_enable_3(1'b1),
        .dout_enable_4(1'b0), .dout_enable_5(1'b0), .dout_enable_6(1'b0), .dout_enable_7(1'b0),
        .dout_valid_0(dout_valid), .dout_valid_1(dout_valid), .dout_valid_2(dout_valid),
        .dout_valid_3(dout_valid), .dout_valid_4(1'b0), .dout_valid_5(1'b0), .dout_valid_6(1'b0),
        .dout_valid_7(1'b0),
        .dout_valid_out_0(dout_valid_out), .dout_valid_out_1(), .dout_valid_out_2(),
        .dout_valid_out_3(), .dout_valid_out_4(), .dout_valid_out_5(), .dout_valid_out_6(),
        .dout_valid_out_7(),
        .dout_data_0(dout[0]), .dout_data_1(dout[1]), .dout_data_2(dout[2]), .dout_data_3(dout[3]),
        .dout_data_4(), .dout_data_5(), .dout_data_6(), .dout_data_7(), .dout_unf());

    // After its start util_rfifo reads the cells 0..23 before the first response
    localparam int RFIFO_LEAD = 24;
    rails_t rf_q[$];
    int rf_seen = 0, rf_checked = 0;
    always @(posedge clk) if (!rst && dac_rsp_valid) rf_q.push_back(dac_rsp_data);
    always @(posedge dout_clk) begin
        if (dout_valid_out) begin
            rf_seen++;
            if (rf_seen > RFIFO_LEAD) begin
                if (rf_q.size() == 0) $fatal(1, "util_rfifo read ahead of the responses");
                if (dout != rf_q[0]) $fatal(1, "util_rfifo: %h, expected %h", dout, rf_q[0]);
                void'(rf_q.pop_front());
                rf_checked++;
            end
        end
    end

    // util_upack2: data one clock after the request, zeros without valid when the DMA is empty
    int dma_pct = 100;
    logic [15:0] dma_n = 1;
    always @(posedge clk) begin
        upack_rd_valid <= 1'b0;
        upack_rd_data  <= 'x;
        if (upack_rd_en) begin
            if ($urandom_range(99) < dma_pct) begin
                upack_rd_valid <= 1'b1;
                upack_rd_data  <= {4{dma_n}};
                dma_n          <= dma_n + 1'b1;
            end else begin
                upack_rd_data <= '0;
            end
        end
    end

    // Every request has one response after exactly two clocks, from the source of its clock
    logic req_1 = 0, req_2 = 0, dir_1, dir_2, dma_v;
    rails_t dma_d;
    int responses = 0, dma_responses = 0;
    always @(posedge clk) begin
        req_1 <= dac_req && !rst;
        req_2 <= req_1 && !rst;
        dir_1 <= direct;
        dir_2 <= dir_1;
        dma_v <= upack_rd_valid;
        dma_d <= upack_rd_data;
        if (!rst && dac_rsp_valid !== req_2) $fatal(1, "response without request or the reverse");
        if (upack_rd_en !== (dac_req && !direct)) $fatal(1, "upack_rd_en");
        if (!rst && dac_rsp_valid) begin
            responses++;
            if (!dir_2) begin
                dma_responses++;
                if (dac_rsp_data !== (dma_v ? dma_d : '0)) $fatal(1, "DMA path data");
            end
        end
    end

    // Reference interpolator
    logic ref_rst = 1, ref_iv = 0, ref_ir, ref_ov;
    rails_t ref_id, ref_od;
    pd_interp_chain u_ref (
        .clk(clk), .rst(ref_rst), .log2_factor(interp_log2), .in_valid(ref_iv), .in_ready(ref_ir),
        .in_data(ref_id), .out_valid(ref_ov), .out_ready(1'b1), .out_data(ref_od));
    rails_t ref_out[$];
    always @(posedge clk) if (!ref_rst && ref_ov) ref_out.push_back(ref_od);

    // Captured and expected DAC samples
    rails_t got[$], exp_q[$];
    bit     may_wait[$];  // zeros are allowed before this sample: a burst begins here
    bit     capture = 0;
    always @(posedge clk) if (capture && dac_rsp_valid && dir_2) got.push_back(dac_rsp_data);

    // Output position of every underflow
    int uf_at[$];
    logic [31:0] last_uf = 0;
    always @(posedge clk) begin
        if (stats.underflows > last_uf) uf_at.push_back(got.size());
        last_uf <= stats.underflows;
    end

    logic [63:0] last_consumed = 0;
    always @(posedge clk) begin
        if (stats.consumed < last_consumed && stats.consumed != 0) $fatal(1, "consumed went back");
        last_consumed <= stats.consumed;
    end

    // Stream generator
    longint offset = 0, lost = 0;
    byte unsigned bytes[$];
    rails_t samples[$], carry[$];

    function automatic bit is_adlns();
        return format == FMT_AD8 || format == FMT_AD6;
    endfunction

    // ADLNS: at least n times 24 bytes, in whole groups. No all-zero samples here either.
    task automatic make_adlns(input int n);
        int nch, group_n, groups;
        bytes.delete();
        nch     = two_ch ? 2 : 1;
        group_n = format == FMT_AD6 ? 25 : 11;
        groups  = (n + group_n - 1) / group_n;
        ref_clear();
        for (int k = 0; k < groups * (format == FMT_AD6 ? 384 : 128) / nch; k++) begin
            for (int c = 0; c < nch; c++) begin
                ref_put_sample(c, 15000 + $urandom_range(9999), $urandom_range(60000) - 30000);
            end
        end
        n = ref_encode(format == FMT_AD6 ? 6 : 8, nch);
        for (int i = 0; i < n; i++) bytes.push_back(8'(ref_byte(i)));
    endtask

    // What bytes[] decodes to; lost datagrams are zeros in it
    task automatic decode_adlns();
        int nch, n;
        rails_t s;
        nch = two_ch ? 2 : 1;
        ref_clear();
        foreach (bytes[i]) ref_put_byte(32'(bytes[i]));
        n = ref_decode(format == FMT_AD6 ? 6 : 8, nch);
        samples.delete();
        for (int k = 0; k < n; k++) begin
            s = '0;
            for (int c = 0; c < nch; c++) begin
                s[2*c + (!two_ch && ch_sel ? 2 : 0)]     = 16'(ref_sample(c, 2 * k));
                s[2*c + (!two_ch && ch_sel ? 2 : 0) + 1] = 16'(ref_sample(c, 2 * k + 1));
            end
            samples.push_back(s);
        end
    endtask

    // n packets of 8 samples; the packer works on bytes, as the format table does
    task automatic make_stream(input int n);
        logic signed [15:0] v[4][8];
        logic [95:0] bits;
        byte unsigned rail[4][12];
        rails_t s;
        int rails_n;
        rails_n = two_ch ? 4 : 2;
        bytes.delete();
        samples.delete();
        for (int p = 0; p < n; p++) begin
            for (int k = 0; k < 8; k++) begin
                s = '0;
                for (int r = 0; r < rails_n; r++) begin
                    case (format)
                        FMT_CS16: v[r][k] = 16'($urandom);
                        FMT_CS12: v[r][k] = 16'($signed(12'($urandom)));
                        default:  v[r][k] = 16'($signed(8'($urandom)));
                    endcase
                    // No all-zero samples: the checker tells holes from data by them
                    if (r == 0 && v[r][k] == 0) v[r][k] = 1;
                    s[r + (!two_ch && ch_sel ? 2 : 0)] =
                        format == FMT_CS16 ? v[r][k] : format == FMT_CS12 ? v[r][k] << 4 :
                        v[r][k] << 8;
                end
                samples.push_back(s);
            end
            if (format == FMT_CS12) begin
                for (int r = 0; r < rails_n; r++) begin
                    for (int k = 0; k < 8; k++) bits[95 - 12*k -: 12] = v[r][k][11:0];
                    for (int b = 0; b < 12; b++) rail[r][b] = bits[95 - 8*b -: 8];
                end
                for (int g = 0; g < 6; g++) begin
                    for (int r = 0; r < rails_n; r++) begin
                        bytes.push_back(rail[r][2*g]);
                        bytes.push_back(rail[r][2*g + 1]);
                    end
                end
            end else begin
                for (int k = 0; k < 8; k++) begin
                    for (int r = 0; r < rails_n; r++) begin
                        bytes.push_back(v[r][k][7:0]);
                        if (format == FMT_CS16) bytes.push_back(v[r][k][15:8]);
                    end
                end
            end
        end
    endtask

    function automatic int sample_bytes_x2();
        return (format == FMT_CS16 ? 8 : format == FMT_CS12 ? 6 : 4) * (two_ch ? 2 : 1);
    endfunction

    task automatic send_datagram(input int first, input int len, input int gap, input bit eob);
        for (int i = 0; i < len; i += 8) begin
            w_en <= 1;
            for (int b = 0; b < 8; b++) w_data[8*b +: 8] <= bytes[first + i + b];
            @(posedge w_clk);
        end
        w_en <= 0;
        dw_en <= 1;
        dw_data <= '{eob: eob, offset_words: 45'((offset + first) / 8), gap_words: 24'(gap / 8),
                     len_words: 11'(len / 8)};
        @(posedge w_clk);
        dw_en <= 0;
    endtask

    // Adds samples[] to the expected output as one burst
    task automatic expect_burst();
        int last, first;
        if (interp_log2 == 0) begin
            ref_out = samples;
        end else begin
            @(posedge clk) ref_rst <= 1;
            repeat (4) @(posedge clk);
            ref_rst <= 0;
            @(posedge clk);
            ref_out.delete();
            for (int i = 0; i < samples.size() + 512; i++) begin
                ref_iv <= 1;
                ref_id <= i < samples.size() ? samples[i] : '0;
                do @(posedge clk); while (!ref_ir);
            end
            ref_iv <= 0;
            repeat (50) @(posedge clk);
        end
        first = 0;
        while (ref_out[first] == 0) first++;
        last = ref_out.size() - 1;
        while (ref_out[last] == 0) last--;
        if (((last + 1) >> interp_log2) - samples.size() > tail_max)
            tail_max = ((last + 1) >> interp_log2) - samples.size();
        for (int i = first; i <= last; i++) begin
            exp_q.push_back(ref_out[i]);
            may_wait.push_back(i == first);
        end
    endtask
    int tail_max = 0;

    // Sends one burst. pause_pct: datagrams before which the sender waits for an underflow
    int pending_gap = 0;
    int max_packets = 40, pause_pct = 0, pauses = 0, wait_clocks = 0, drops = 0;
    int fixed_packets = 0;  // datagram size, 0: random up to max_packets
    int first_packets = 0;  // size of the first datagram, 0: as the others
    task automatic send_burst(input int packets, input int drop_pct, input bit eob);
        int pos, len, gap, unit;
        int start[$], size[$];
        bit drop[$];
        if (is_adlns()) make_adlns(packets);
        else make_stream(packets);
        unit = format == FMT_CS12 && two_ch ? 48 : 24;
        pos  = 0;
        while (pos < bytes.size()) begin
            len = first_packets != 0 ? first_packets * unit :
                  max_packets == 0 ? 8928 :
                  (fixed_packets != 0 ? fixed_packets : $urandom_range(1, max_packets)) * unit;
            first_packets = 0;
            if (pos + len > bytes.size()) len = bytes.size() - pos;
            start.push_back(pos);
            size.push_back(len);
            pos += len;
            drop.push_back(pos < bytes.size() && $urandom_range(99) < drop_pct);
        end
        foreach (drop[d]) begin
            if (drop[d]) begin
                drops++;
                if (is_adlns()) begin
                    for (int i = start[d]; i < start[d] + size[d]; i++) bytes[i] = '0;
                end else begin
                    for (int i = start[d] * 2 / sample_bytes_x2();
                         i < (start[d] + size[d]) * 2 / sample_bytes_x2(); i++) samples[i] = '0;
                end
            end
        end
        if (is_adlns()) decode_adlns();
        // Without EOB the interpolator goes on with the next call
        samples = {carry, samples};
        carry.delete();
        if (eob) expect_burst();
        else carry = samples;
        gap = pending_gap;
        pending_gap = 0;
        @(posedge w_clk);
        foreach (drop[d]) begin
            if (drop[d]) begin
                gap += size[d];
            end else begin
                if ($urandom_range(99) < pause_pct) begin
                    logic [31:0] n;
                    n = stats.underflows;
                    wait (stats.underflows != n || (!stats.running && fifo_level == 0));
                    repeat ($urandom_range(400)) @(posedge w_clk);
                    pauses++;
                end
                while (w_level > 30000) @(posedge w_clk);
                send_datagram(start[d], size[d], gap, eob && d == drop.size() - 1);
                gap = 0;
                if (wait_clocks != 0) repeat ($urandom_range(wait_clocks)) @(posedge w_clk);
            end
        end
        offset += bytes.size();
    endtask

    task automatic start_run();
        @(posedge clk);
        run <= 0;
        repeat (10) @(posedge clk);
        if (stats.running) $fatal(1, "running after run = 0");
        while (fifo_valid || desc_valid) @(posedge clk);
        offset = 0;
        got.delete();
        uf_at.delete();
        exp_q.delete();
        may_wait.delete();
        last_consumed = 0;
        direct  <= 1;
        run     <= 1;
        capture = 1;
        repeat (5) @(posedge clk);
        if (stats.consumed != 0 || stats.underflows != 0 || stats.underflow_samples != 0 ||
            stats.fill != 0) $fatal(1, "counters not cleared by run");
    endtask

    // Waits until everything is played
    task automatic finish_bursts();
        int quiet;
        quiet = 0;
        while (quiet < 200) begin
            @(posedge clk);
            quiet = (stats.running || fifo_level != 0 || desc_valid) ? 0 : quiet + 1;
        end
    endtask

    int total_samples = 0, total_holes = 0;
    task automatic check(input bit underflows);
        int i, holes, uf_n;
        bit lead;  // an underflow before the first non-zero output of a burst: its zeros look
                   // like those before the burst, so holes is too low
        i = 0;
        holes = 0;
        uf_n = 0;
        lead = 0;
        foreach (got[g]) begin
            while (uf_n < uf_at.size() && uf_at[uf_n] <= g) begin
                if (i < exp_q.size() && may_wait[i]) lead = 1;
                uf_n++;
            end
            if (i < exp_q.size() && got[g] === exp_q[i]) i++;
            else if (got[g] === '0) holes += int'(i > 0 && i < exp_q.size() && !may_wait[i]);
            else $fatal(1, "output %0d: %h, expected %h (sample %0d of %0d)", g, got[g],
                        i < exp_q.size() ? exp_q[i] : 64'hx, i, exp_q.size());
        end
        if (i != exp_q.size()) $fatal(1, "played %0d samples of %0d", i, exp_q.size());
        if (stats.consumed != 64'(offset))
            $fatal(1, "consumed %0d of %0d", stats.consumed, offset);
        if (!underflows && (holes != 0 || stats.underflows != 0 || stats.underflow_samples != 0))
            $fatal(1, "%0d holes, %0d underflows", holes, stats.underflows);
        if (underflows && (stats.underflows == 0 || holes > int'(stats.underflow_samples) ||
                           (!lead && holes != int'(stats.underflow_samples))))
            $fatal(1, "%0d holes, underflows %0d, samples %0d", holes, stats.underflows,
                   stats.underflow_samples);
        total_samples += i;
        total_holes += holes;
    endtask

    // A stream that is completely in the FIFO, or comes in time, at one sample per clock
    task automatic test_full_rate();
        start_run();
        max_packets = $urandom_range(1) ? 2 : 60;
        start_level = (FIFO_AW + 1)'(1 << FIFO_AW);
        send_burst($urandom_range(150, 300), 0, 1);
        finish_bursts();
        check(0);
        // Starts while the rest is still being written
        start_level = 100;
        send_burst($urandom_range(150, 300), 10, 1);
        send_burst(1, 0, 1);
        send_burst($urandom_range(1, 40), 10, 1);
        finish_bursts();
        check(0);
    endtask

    task automatic test_underflows();
        start_run();
        max_packets = 10;
        start_level = 20;
        pause_pct   = 15;
        while (stats.underflows == 0 || pauses == 0) send_burst(100, 5, 1);
        pause_pct = 0;
        finish_bursts();
        check(1);
        pauses = 0;
    endtask

    // A sender slower than the DAC: holes at random places, and bursts recover between them
    task automatic test_slow_sender();
        start_run();
        max_packets = 1;
        start_level = 12;
        wait_clocks = 200 << interp_log2;
        send_burst(150, 0, 1);
        wait_clocks = 0;
        finish_bursts();
        check(1);
    endtask

    task automatic test_abort();
        logic [63:0] consumed;
        start_run();
        max_packets = 20;
        start_level = 50;
        send_burst(300, 0, 1);
        while (stats.consumed < 2000) @(posedge clk);
        repeat ($urandom_range(50)) @(posedge clk);
        run <= 0;
        repeat (4) @(posedge clk);
        repeat (300) begin
            @(posedge clk);
            if (dac_rsp_valid && dac_rsp_data !== '0) $fatal(1, "output after run = 0");
        end
        if (stats.running) $fatal(1, "still running");
        consumed = stats.consumed;
        if (consumed < 2000) $fatal(1, "counters lost by run = 0");
        repeat (3000) @(posedge clk);
        if (fifo_valid || desc_valid || fifo_level != 0) $fatal(1, "FIFO not emptied");
        if (stats.consumed != consumed) $fatal(1, "consumed moves after run = 0");
        start_run();
        send_burst(30, 0, 1);
        finish_bursts();
        check(0);
    endtask

    task automatic wait_start(output int clocks);
        clocks = 0;
        while (!stats.running) begin
            @(posedge clk);
            if (++clocks > 4 * START_TIMEOUT) $fatal(1, "no start");
        end
    endtask

    task automatic test_start();
        int clocks;
        // EOB starts a burst below the start level, also behind other datagrams and gaps
        start_run();
        start_level = 10000;
        max_packets = 1;
        send_burst(30, 25, 1);
        wait_start(clocks);
        if (clocks > 60) $fatal(1, "EOB started the burst after %0d clocks", clocks);
        finish_bursts();
        check(0);

        // The start level
        start_run();
        start_level = 900;
        max_packets = 1;
        wait_clocks = 5;
        fork
            send_burst(format == FMT_CS8 ? 600 : 300, 0, 1);
            begin
                while (!stats.running) begin
                    @(posedge clk);
                    if (fifo_level < 890 && stats.running) $fatal(1, "started too early");
                end
                if (fifo_level > 1200) $fatal(1, "started too late");
            end
        join
        wait_clocks = 0;
        finish_bursts();
        check(0);

        // Silence; a new datagram starts the wait again. Without EOB the end is an underflow.
        start_run();
        start_level = 10000;
        send_burst(1, 0, 0);
        repeat (START_TIMEOUT * 3 / 4) @(posedge clk);
        send_burst(1, 0, 0);
        wait_start(clocks);
        if (clocks < START_TIMEOUT || clocks > START_TIMEOUT + 60)
            $fatal(1, "timeout start after %0d clocks", clocks);
        while (stats.running) @(posedge clk);
        repeat (10) @(posedge clk);
        if (stats.underflows != 1 || stats.underflow_samples == 0)
            $fatal(1, "end without EOB: %0d underflows", stats.underflows);
        // Nothing is lost: what is still in the filter comes out with the next data
        send_burst(5, 0, 1);
        finish_bursts();
        check(1);
    endtask

    // A loss too long to be played: the offset jumps, the output does not wait for it
    task automatic test_jump();
        start_run();
        start_level = 10000;
        max_packets = 3;
        send_burst(20, 0, 1);
        offset += 64'd24 << 40;
        send_burst(20, 0, 1);
        finish_bursts();
        check(0);
    endtask

    // Whole datagrams of the sizes on the wire, also the largest; the FIFO nearly full and read
    // without a break over thousands of words
    task automatic test_sizes(input bit full);
        int unit, bytes_n, packets, n;
        unit = format == FMT_CS12 && two_ch ? 48 : 24;
        foreach (sizes[k]) begin
            start_run();
            start_level = (FIFO_AW + 1)'(1 << FIFO_AW);
            fixed_packets = sizes[k] / unit;
            bytes_n = full && sizes[k] > 2000 ? 235000 : 5 * sizes[k];
            send_burst(bytes_n * 2 / (8 * sample_bytes_x2()), 0, 1);
            finish_bursts();
            check(0);
            // The start level itself is enough, and one datagram less is not
            start_run();
            packets = 3 * (sizes[k] / (12 * sample_bytes_x2()) + 1);
            n = packets * 4 * sample_bytes_x2();
            start_level = (FIFO_AW + 1)'(2 * n / 8);
            send_burst(packets, 0, 0);
            repeat (100) @(posedge clk);
            if (stats.running || stats.fill != 32'(n))
                $fatal(1, "size %0d: running %0d, fill %0d", sizes[k], stats.running, stats.fill);
            send_burst(packets, 0, 0);
            repeat (40) @(posedge clk);
            if (!stats.running) $fatal(1, "size %0d: not started at the start level", sizes[k]);
            carry.delete();
        end
        fixed_packets = 0;
    endtask
    int sizes[4] = '{24, 1440, 8928, 8952};

    // Less data than the prefetch wants, and no EOB: it is played after the timeout, ends in one
    // underflow and leaves nothing behind that would start the player again
    task automatic test_short();
        start_run();
        start_level = 10000;
        // At x8 the output of fewer samples is all zeros, which check() cannot tell from a hole
        send_burst(interp_log2 == 3 ? 2 : 1, 0, 0);
        repeat (START_TIMEOUT + 600) @(posedge clk);
        if (stats.running || stats.underflows != 1)
            $fatal(1, "short: running %0d, underflows %0d", stats.running, stats.underflows);
        repeat (2 * START_TIMEOUT) @(posedge clk);
        if (stats.running || stats.underflows != 1)
            $fatal(1, "short: played again, underflows %0d", stats.underflows);
        // From the first datagram on
        start_level = 0;
        send_burst(1, 0, 0);
        repeat (60) @(posedge clk);
        send_burst(10, 0, 1);
        finish_bursts();
        check(1);
    endtask

    // A short datagram and then a long one: while the long one is being written, the FIFO is above
    // the start level, but there is little to play
    task automatic test_level_race();
        start_run();
        start_level = 100;
        first_packets = 1;
        max_packets   = 0;
        send_burst(8640 / (4 * sample_bytes_x2()), 0, 1);
        finish_bursts();
        check(0);
    endtask

    // More gaps before the start level than the read-ahead holds: the level still counts
    task automatic test_many_gaps();
        int clocks;
        start_run();
        start_level = 600;
        max_packets = 1;
        // Played gaps must not count as words that left the FIFO
        send_burst(1200 / (4 * sample_bytes_x2()), 50, 1);
        finish_bursts();
        send_burst(1, 0, 0);
        repeat (100) @(posedge clk);
        if (stats.running) $fatal(1, "many gaps: started below the level");
        // About 1000 words arrive, the read-ahead holds about 200
        send_burst(16000 / (4 * sample_bytes_x2()), 50, 0);
        wait_start(clocks);
        if (clocks > 60) $fatal(1, "many gaps: started after %0d clocks", clocks);
        carry.delete();
    endtask

    // A gap of more than 2^16 words, played as zeros
    task automatic test_long_gap();
        int n;
        start_run();
        start_level = 10000;
        max_packets = 3;
        send_burst(20, 0, 0);
        n = 70080 * 8;
        for (int i = 0; i < n * 2 / sample_bytes_x2(); i++) carry.push_back('0);
        offset += n;
        pending_gap = n;
        send_burst(20, 0, 1);
        finish_bursts();
        check(0);
    endtask

    // A gap counts towards the start level: a host whose first window was lost sends one datagram
    // per stall time and needs playback to move
    task automatic test_gap_level();
        int n, clocks;
        start_run();
        start_level = 10000;
        max_packets = 3;
        send_burst(20, 0, 0);
        repeat (100) @(posedge clk);
        if (stats.running) $fatal(1, "gap level: started below the level");
        n = 10080 * 8;
        for (int i = 0; i < n * 2 / sample_bytes_x2(); i++) carry.push_back('0);
        offset += n;
        pending_gap = n;
        send_burst(1, 0, 0);
        wait_start(clocks);
        if (clocks > 60) $fatal(1, "gap level: started after %0d clocks", clocks);
        // The reference of a long burst at x2 and above takes longer than the gap lasts
        send_burst(20, 0, 1);
        finish_bursts();
        check(stats.underflows != 0);
    endtask

    task automatic test_mux();
        capture = 0;
        for (int i = 0; i < 6; i++) begin
            dma_pct = i[0] ? 70 : 100;
            start_run();
            capture = 0;
            max_packets = 5;
            start_level = 20;
            fork
                send_burst(100, 0, 1);
                repeat (3000) begin
                    @(posedge clk);
                    if ($urandom_range(i < 3 ? 40 : 2) == 0) direct <= ~direct;
                end
            join
        end
        direct <= 0;
        run    <= 0;
        repeat (200) @(posedge clk);
    endtask

    int first = 0;
    initial begin
        void'($value$plusargs("first=%d", first));
        repeat (10) @(posedge clk);
        rst <= 0;
        repeat (10) @(posedge clk);
        dout_rst <= 0;
        repeat (100) @(posedge clk);
        if (dma_responses == 0) $fatal(1, "no DMA path after reset");

        for (int c = first; c < 36; c++) begin
            // The channel is selected before the interpolator
            if (!$test$plusargs("all") && (c / 3) % 3 == 1 && (c / 9 == 1 || c / 9 == 2)) continue;
            run <= 0;
            repeat (5) @(posedge clk);
            format      <= fmt_t'(c % 3);
            two_ch      <= (c / 3) % 3 == 2;
            ch_sel      <= (c / 3) % 3 == 1;
            interp_log2 <= 2'(c / 9);
            @(posedge clk);
            div = 4;
            test_full_rate();
            test_start();
            test_jump();
            if (c < 9 || c >= 33) test_sizes(c == 0 || c == 7);
            test_level_race();
            test_many_gaps();
            test_gap_level();
            test_short();
            if (c == 6) test_long_gap();
            test_abort();
            div = (c % 2 != 0) ? 4 : 5;
            test_underflows();
            test_slow_sender();
            if (c % 5 == 0) test_mux();
            configs++;
            $display("ok format %0d two_ch %0d ch_sel %0d interp %0d", format, two_ch, ch_sel,
                     1 << interp_log2);
        end
        for (int c = 0; c < 12; c++) begin
            run <= 0;
            repeat (5) @(posedge clk);
            format      <= c % 2 != 0 ? FMT_AD6 : FMT_AD8;
            two_ch      <= (c / 2) % 3 == 2;
            ch_sel      <= (c / 2) % 3 == 1;
            interp_log2 <= 2'(c / 6);
            @(posedge clk);
            div = 4;
            test_full_rate();
            test_level_race();
            test_abort();
            div = c / 6 != 0 ? 4 : 5;
            test_underflows();
            test_slow_sender();
            configs++;
            $display("ok format %0d two_ch %0d ch_sel %0d interp %0d", format, two_ch, ch_sel,
                     1 << interp_log2);
        end
        if (drops == 0 || total_holes == 0 || rf_checked < responses - 100)
            $fatal(1, "not covered: %0d gaps, %0d holes, %0d of %0d responses", drops, total_holes,
                   rf_checked, responses);
        $display("samples %0d, holes %0d, gaps %0d, responses %0d (DMA %0d), filter tail %0d",
                 total_samples, total_holes, drops, responses, dma_responses, tail_max);
        $display("PASS tb_tx_frontend");
        $finish;
    end
    // One configuration takes about 3 ms
    int configs = 0;
    always begin
        automatic int n = configs;
        #100ms;
        if (configs == n) $fatal(1, "timeout: running %0d, FIFO %0d, underflows %0d, sent %0d",
                                     stats.running, fifo_level, stats.underflows, offset);
    end
endmodule
