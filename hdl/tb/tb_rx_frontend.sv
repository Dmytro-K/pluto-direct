// SPDX-License-Identifier: BSD-2-Clause
// pd_rx_frontend: every format and channel mask at every factor against a model written from
// the wire format description, sync bursts, and restarts in the middle of a running stream.
`timescale 1ns / 1ps
module tb_rx_frontend;
    localparam int BURSTS_PER_SYNC = 32768;
    localparam logic [7:0] MAGIC[20] = '{
        8'ha1, 8'h5c, 8'h1e, 8'hab, 8'hd2, 8'hc5, 8'hef, 8'h12, 8'h37, 8'h9a,
        8'h4d, 8'h6b, 8'he1, 8'hf0, 8'h8a, 8'h3c, 8'h56, 8'h7d, 8'h91, 8'h24};

    typedef enum {CONST, NOISE, COUNT} source_t;

    logic clk = 0;
    always #8.138ns clk = ~clk;

    logic             rst = 1;
    logic [1:0]       decim_log2 = 0;
    logic [3:0]       in_enable = 0;
    logic             in_valid = 0;
    logic [3:0][15:0] in_data = '0;
    logic [3:0]       pack_enable;
    logic             pack_valid;
    logic [3:0][15:0] pack_data;

    logic smp_valid;
    logic [3:0][15:0] smp_data;
    pd_rx_frontend dut (.*);

    // Taken out of reset at every change, so it knows nothing from before the change
    logic             fresh_rst = 1;
    logic [3:0]       fresh_enable;
    logic             fresh_valid;
    logic [3:0][15:0] fresh_data;

    pd_rx_frontend fresh (
        .clk        (clk),
        .rst        (fresh_rst),
        .decim_log2 (decim_log2),
        .in_enable  (in_enable),
        .in_valid   (in_valid),
        .in_data    (in_data),
        .pack_enable(fresh_enable),
        .pack_valid (fresh_valid),
        .pack_data  (fresh_data)
    );

    // Everything that leaves towards util_cpack2
    logic [3:0][15:0] words[$];
    int               errors = 0;
    logic             check_dense = 0;
    int               position = 0;   // word within a CS12 burst

    always @(posedge clk) begin
        if (pack_valid) words.push_back(pack_data);
        // The six words of a burst come back to back
        if (check_dense) begin
            if (position != 0 && !pack_valid) $fatal(1, "gap or cut in a CS12 burst");
            if (pack_valid) position = (position + 1) % 6;
        end
    end

    // Source: a new sample in every valid clock
    source_t kind = NOISE;
    int      valid_mode = 0;   // 0 off, 1 dense, 2 bursts of 8, 3 random
    int      cycle = 0;
    int      count = 0;
    int      seed;

    function automatic logic [3:0][15:0] next_sample();
        logic [3:0][15:0] s;
        for (int r = 0; r < 4; r++) begin
            case (kind)
                CONST: s[r] = 16'sd2047;
                // Bit 15:12 of the ADC word repeat the sign; rail r is recognisable
                COUNT: s[r] = 16'(signed'(12'(count * 4 + r)));
                default: s[r] = 16'(signed'(12'($random(seed))));
            endcase
        end
        return s;
    endfunction

    always @(negedge clk) begin
        case (valid_mode)
            0: in_valid = 0;
            1: in_valid = 1;
            2: in_valid = cycle % 11 < 8;
            default: in_valid = $urandom_range(2) == 0;
        endcase
        cycle++;
        if (in_valid) begin
            in_data = next_sample();
            count++;
        end
    end

    // Changes the configuration with the source off and runs `samples` from a fixed seed, so
    // the same factor always yields the same decimated samples
    task automatic run(logic [3:0] enable, int log2, int mode, int samples);
        valid_mode = 0;
        repeat (80) @(posedge clk);
        #1ns;
        words.delete();
        position = 0;
        in_enable = enable;
        decim_log2 = 2'(log2);
        repeat (20) @(posedge clk);
        #1ns;
        seed = 12345 + log2;
        count = 0;
        cycle = 0;
        valid_mode = mode;
        while (count < samples) @(posedge clk);
        #1ns;
        valid_mode = 0;
        repeat (80) @(posedge clk);
        #1ns;
    endtask

    logic [3:0][15:0] samples[$];   // after decimation, as CS16 shows them
    int               sync_seen[2] = '{0, 0};

    // Model of one channel: the words that belong to it, from the reference samples
    task automatic check_channel(int ch, logic en_i, logic en_q);
        if (pack_enable[2*ch] != (en_i || en_q) || pack_enable[2*ch+1] != en_q)
            $fatal(1, "channel %0d: pack_enable %b", ch, pack_enable);
        if (en_i && en_q) begin
            if (words.size() != samples.size()) $fatal(1, "CS16: %0d words", words.size());
            foreach (words[n]) begin
                if (words[n][2*ch+:2] != samples[n][2*ch+:2]) $fatal(1, "CS16 word %0d", n);
            end
        end else if (en_i) begin
            int err[2], acc, v, got;
            err = '{0, 0};
            if (words.size() != samples.size()) $fatal(1, "CS8: %0d words", words.size());
            foreach (words[n]) begin
                for (int q = 0; q < 2; q++) begin
                    acc = int'(signed'(samples[n][2*ch+q])) + err[q];
                    v = int'($floor((acc + 8) / 16.0));
                    if (v > 127) v = 127;
                    if (v < -128) v = -128;
                    err[q] = acc - 16 * v;
                    if (err[q] > 2040) err[q] = 2040;
                    got = int'(signed'(words[n][2*ch][8*q+:8]));
                    if (got != v) $fatal(1, "CS8 sample %0d: %0d, expected %0d", n, got, v);
                end
            end
        end else begin
            logic [191:0] bits;      // the 24 bytes of a burst in stream order
            logic [95:0]  i_bits, q_bits;
            logic [7:0]   want, got;
            int           bursts;
            bursts = samples.size() / 8;
            if (words.size() != bursts * 6) $fatal(1, "CS12: %0d words, %0d samples", words.size(),
                                                   samples.size());
            for (int b = 0; b < bursts; b++) begin
                for (int s = 0; s < 8; s++) begin
                    i_bits[95-12*s-:12] = samples[b*8+s][2*ch][11:0];
                    q_bits[95-12*s-:12] = samples[b*8+s][2*ch+1][11:0];
                end
                if (b % BURSTS_PER_SYNC == BURSTS_PER_SYNC - 1) sync_seen[ch]++;
                for (int byte_n = 0; byte_n < 24; byte_n++) begin
                    got = words[b*6+byte_n/4][2*ch+(byte_n/2)%2][8*(byte_n%2)+:8];
                    if (b % BURSTS_PER_SYNC == BURSTS_PER_SYNC - 1) begin
                        want = byte_n < 20 ? MAGIC[byte_n] : sync_seen[ch][8*(byte_n-20)+:8];
                    end else if ((byte_n / 2) % 2 == 0) begin
                        want = i_bits[95-8*(byte_n/4*2+byte_n%2)-:8];
                    end else begin
                        want = q_bits[95-8*(byte_n/4*2+byte_n%2)-:8];
                    end
                    if (got != want)
                        $fatal(1, "CS12 burst %0d byte %0d: %h, not %h", b, byte_n, got, want);
                end
            end
        end
    endtask

    task automatic check_formats(int log2, int mode, int n);
        static logic [1:0] pairs[4] = '{2'b00, 2'b11, 2'b01, 2'b10};   // {Q, I}
        check_dense = 0;
        run(4'b1111, log2, mode, n);
        samples = words;
        if (samples.size() != n >> log2) $fatal(1, "x%0d: %0d samples", 1 << log2, samples.size());
        for (int f = 1; f < 4; f++) begin
            for (int mask = 1; mask < 4; mask++) begin
                logic [3:0] enable;
                enable = {mask[1] ? pairs[f] : 2'b00, mask[0] ? pairs[f] : 2'b00};
                check_dense = f == 3;
                run(enable, log2, mode, n);
                for (int ch = 0; ch < 2; ch++) begin
                    if (mask[ch]) check_channel(ch, pairs[f][0], pairs[f][1]);
                end
            end
        end
        check_dense = 0;
    endtask

    // CS12 bursts of a counting source: complete, consecutive inside, equal on both channels.
    // Returns the counter value of the first sample.
    task automatic check_bursts(output int first_sample, output int last_sample);
        logic [95:0] bits[4];
        int          start, v;
        if (words.size() % 6 != 0) $fatal(1, "%0d words are not whole bursts", words.size());
        first_sample = -1;
        last_sample = -1;
        for (int b = 0; b < words.size() / 6; b++) begin
            for (int w = 0; w < 6; w++) begin
                for (int r = 0; r < 4; r++)
                    bits[r][95-16*w-:16] = {words[b*6+w][r][7:0], words[b*6+w][r][15:8]};
            end
            start = int'(bits[0][95-:12]) / 4;
            for (int s = 0; s < 8; s++) begin
                for (int r = 0; r < 4; r++) begin
                    v = int'(bits[r][95-12*s-:12]);
                    if (v != ((start + s) * 4 + r) % 4096)
                        $fatal(1, "burst %0d sample %0d rail %0d: %0d", b, s, r, v);
                end
            end
            if (b == 0) first_sample = start;
            last_sample = start + 7;
        end
    endtask

    task automatic check_restarts();
        int mark, first_sample, last_sample;
        kind = COUNT;

        // New enables while samples keep coming
        repeat (50) begin
            valid_mode = 1 + $urandom_range(2);
            check_dense = 0;
            case ($urandom_range(2))
                0: in_enable = 4'b1111;
                1: in_enable = 4'b0101;
                default: in_enable = 4'b0000;
            endcase
            decim_log2 = 0;
            repeat (100 + $urandom_range(20)) @(posedge clk);
            #1ns;
            in_enable = 4'b1010;
            mark = count;
            @(posedge clk);
            #1ns;
            words.delete();    // from here on nothing of the previous format may come
            if (pack_enable != 4'b0000) $fatal(1, "util_cpack2 is not restarted");
            position = 0;
            check_dense = 1;
            repeat (200) @(posedge clk);
            #1ns;
            valid_mode = 0;
            repeat (40) @(posedge clk);
            #1ns;
            check_bursts(first_sample, last_sample);
            if (words.size() < 6) $fatal(1, "no data after the change");
            if ((first_sample - mark % 1024 + 1024) % 1024 > 30)
                $fatal(1, "old sample %0d after the change at %0d", first_sample, mark % 1024);
        end

        // New factor under a running CS12 stream: the burst on its way out is completed
        repeat (50) begin
            valid_mode = 1 + $urandom_range(2);
            decim_log2 = 0;
            check_dense = 1;
            in_enable = 4'b1010;
            repeat (100 + $urandom_range(20)) @(posedge clk);
            #1ns;
            decim_log2 = 2'd1 + 2'($urandom_range(2));
            repeat (200 + $urandom_range(20)) @(posedge clk);
            #1ns;
            decim_log2 = 0;
            @(posedge clk);
            repeat (8) @(posedge clk);   // the last burst of the decimated stream
            #1ns;
            if (position != 0) $fatal(1, "burst is still running");
            words.delete();
            repeat (200) @(posedge clk);
            #1ns;
            valid_mode = 0;
            repeat (40) @(posedge clk);
            #1ns;
            check_bursts(first_sample, last_sample);
            if (words.size() < 6) $fatal(1, "no data after the change");
        end
        check_dense = 0;
    endtask

    // Any change under a running stream: the output must be the one of a fresh instance. Only a
    // CS12 burst that is on its way out when the factor changes may come first.
    task automatic check_fresh();
        static logic [3:0] masks[8] = '{4'b0011, 4'b1100, 4'b1111, 4'b0001, 4'b0101, 4'b0010,
                                        4'b1000, 4'b1010};
        logic [3:0] enable, old_enable;
        int         compared, length;
        kind = NOISE;
        compared = 0;
        repeat (2000) begin
            old_enable = in_enable;
            enable = $urandom_range(3) == 0 ? in_enable : masks[$urandom_range(7)];
            valid_mode = 1 + $urandom_range(2);
            length = 100 + $urandom_range(300);
            fresh_rst = 1;
            @(posedge clk);
            #1ns;
            fresh_rst = 0;
            in_enable = enable;
            if (enable == old_enable) decim_log2 = decim_log2 + 2'd1 + 2'($urandom_range(2));
            else decim_log2 = 2'($urandom_range(3));
            @(posedge clk);
            for (int n = 1; n < length; n++) begin
                @(posedge clk);
                if (enable == old_enable && n < 9) continue;
                // util_cpack2 is not ready yet
                if (n < 8 && pack_valid) $fatal(1, "data %0d clocks after the change", n);
                if (pack_enable != fresh_enable || pack_valid != fresh_valid
                    || (pack_valid && pack_data != fresh_data))
                    $fatal(1, "enable %b -> %b, x%0d, clock %0d: not a clean restart",
                           old_enable, enable, 1 << decim_log2, n);
                if (pack_valid) compared++;
            end
            #1ns;
        end
        if (compared < 10000) $fatal(1, "only %0d words compared", compared);
        fresh_rst = 1;
        valid_mode = 0;
    endtask

    // A signal stuck at full scale must stay there in CS8
    task automatic check_cs8_clipping();
        kind = CONST;
        run(4'b0101, 0, 1, 3000);
        foreach (words[n]) begin
            if (words[n][0] != 16'h7f7f) $fatal(1, "CS8 full scale became %h", words[n][0]);
        end
        kind = NOISE;
    endtask

    initial begin
        repeat (5) @(posedge clk);
        #1ns;
        rst = 0;
        for (int log2 = 0; log2 < 4; log2++) begin
            for (int mode = 1; mode < 4; mode++) check_formats(log2, mode, 8000);
        end
        check_cs8_clipping();
        check_restarts();
        check_fresh();

        // Both channels through two sync periods
        kind = NOISE;
        run(4'b1111, 0, 1, (2 * BURSTS_PER_SYNC + 3) * 8);
        samples = words;
        check_dense = 1;
        run(4'b1010, 0, 1, (2 * BURSTS_PER_SYNC + 3) * 8);
        check_channel(0, 0, 1);
        check_channel(1, 0, 1);
        if (sync_seen[0] != 2 || sync_seen[1] != 2) $fatal(1, "sync bursts");
        // The counter goes on after a restart, the period starts anew
        run(4'b1000, 0, 1, (BURSTS_PER_SYNC + 3) * 8);
        samples = samples[0:(BURSTS_PER_SYNC+3)*8-1];
        check_channel(1, 0, 1);
        if (sync_seen[1] != 3) $fatal(1, "sync counter");

        $display("PASS tb_rx_frontend");
        $finish;
    end

    initial begin
        #100ms;
        $fatal(1, "timeout");
    end
endmodule
