// SPDX-License-Identifier: BSD-2-Clause
// pd_adlns_enc and pd_adlns_dec against the codec of the host (adlns_ref.cpp), bit for bit: both
// codecs, every choice of channels, signals from silence to full scale, with and without pauses.
// The decoder also gets bytes no encoder makes.
`timescale 1ns / 1ps
module tb_adlns;
    import adlns_ref_pkg::*;

    localparam int KINDS = 7;

    logic clk = 0;
    always #8 clk = ~clk;

    logic             six = 0;
    logic             run = 0;
    logic [1:0]       channels = 2'b01;
    logic [10:0]      payload_words = 0;
    logic             e_valid = 0, e_out_valid;
    logic [3:0][15:0] e_data = '0;
    logic [63:0]      e_out;

    pd_adlns_enc u_enc (
        .clk(clk), .run(run), .six(six), .channels(channels), .payload_words(payload_words),
        .in_valid(e_valid), .in_data(e_data), .out_valid(e_out_valid), .out_data(e_out));

    logic             rst = 1, d_valid = 0, d_ready, o_valid, o_ready = 0, busy;
    logic [63:0]      d_data = '0;
    logic [3:0][15:0] o_data;

    pd_adlns_dec u_dec (
        .clk(clk), .rst(rst), .six(six), .two_ch(channels == 2'b11), .ch_sel(channels == 2'b10),
        .in_valid(d_valid), .in_ready(d_ready), .in_data(d_data),
        .out_valid(o_valid), .out_ready(o_ready), .out_data(o_data), .busy(busy));

    // ---------------------------------------------------------------- signals

    real phase = 0;

    function automatic int noise(input int amplitude);
        noise = amplitude == 0 ? 0 : $urandom_range(2 * amplitude) - amplitude;
    endfunction

    // full: largest sample; one value of rail r at sample k
    function automatic int signal(input int kind, input int r, input int k, input int full);
        automatic real a;
        automatic int v;
        case (kind)
            0: v = 0;
            1: v = noise(3);
            2: v = noise(full);
            3: v = $rtoi(0.9 * full * $cos(0.02 * k + r));
            4: v = $rtoi(0.99 * full * $cos(1.7 * k + r));
            5: v = (k / 40) % 2 == 0 ? full : -full - 1;  // steps from end to end
            default: begin  // bursts: the scale changes with every block or two
                a = (k / 50) % 3 == 0 ? 1.0 : 0.002;
                v = $rtoi(a * full * $sin(0.11 * k + r)) + noise(full / 200);
            end
        endcase
        signal = v > full ? full : v < -full - 1 ? -full - 1 : v;
    endfunction

    // ---------------------------------------------------------------- encoder

    byte unsigned expected[$];

    always @(posedge clk) begin
        if (run && e_out_valid) begin
            for (int i = 0; i < 8; i++) begin
                automatic byte unsigned want;
                if (expected.size() == 0) $fatal(1, "encoder: more data than expected");
                want = expected.pop_front();
                if (e_out[8*i+:8] !== want) begin
                    $fatal(1, "encoder: six=%0d channels=%b: byte %0d is %02x, not %02x", six,
                           channels, i, e_out[8*i+:8], want);
                end
            end
        end
    end

    // groups of 264 or 600 bytes per datagram
    task automatic encode(input logic s, input logic [1:0] ch, input int groups, input int kind,
                          input int duty);
        automatic int nch = ch == 2'b11 ? 2 : 1;
        automatic int bytes = groups * (s ? 600 : 264);
        automatic int n = (s ? 384 : 128) / nch * groups;
        automatic int datagrams = 3;
        automatic int values[4];
        automatic int k = 0;

        @(posedge clk);
        run <= 0;
        six <= s;
        channels <= ch;
        payload_words <= 11'(bytes / 8);
        repeat (4) @(posedge clk);
        run <= 1;
        for (int d = 0; d < datagrams; d++) begin
            automatic int samples[$];
            ref_clear();
            for (int j = 0; j < n; j++) begin
                for (int r = 0; r < 4; r++) values[r] = signal(kind, r, d * n + j, 2047);
                for (int r = 0; r < 4; r++) samples.push_back(values[r]);
                if (nch == 2) begin
                    ref_put_sample(0, values[0], values[1]);
                    ref_put_sample(1, values[2], values[3]);
                end else begin
                    ref_put_sample(0, values[ch[1] ? 2 : 0], values[ch[1] ? 3 : 1]);
                end
            end
            if (ref_encode(s ? 6 : 8, nch) != bytes) $fatal(1, "reference: wrong length");
            for (int j = 0; j < bytes; j++) expected.push_back(8'(ref_byte(j)));
            for (int j = 0; j < n; j++) begin
                while ($urandom_range(99) >= duty) begin
                    e_valid <= 0;
                    @(posedge clk);
                end
                e_valid <= 1;
                for (int r = 0; r < 4; r++) e_data[r] <= 16'(samples[4*j+r]);
                @(posedge clk);
            end
        end
        // The last block leaves only when samples of the next one follow; it is never complete
        for (k = 0; k < 20; k++) begin
            e_valid <= 1;
            for (int r = 0; r < 4; r++) e_data[r] <= '0;
            @(posedge clk);
        end
        e_valid <= 0;
        repeat (40) @(posedge clk);
        for (k = 0; k < 20 && expected.size() != 0; k++) begin
            e_valid <= 1;
            @(posedge clk);
            e_valid <= 0;
            repeat (30) @(posedge clk);
        end
        if (expected.size() != 0) $fatal(1, "encoder: %0d bytes are missing", expected.size());
        run <= 0;
        repeat (3) @(posedge clk);
    endtask

    // ---------------------------------------------------------------- decoder

    logic [3:0][15:0] want_samples[$];
    int               got = 0, first_at = 0, last_at = 0, now = 0;
    int               ready_duty = 100;

    always @(posedge clk) begin
        now <= now + 1;
        o_ready <= $urandom_range(99) < ready_duty;
        if (!rst && o_valid && o_ready) begin
            automatic logic [3:0][15:0] want;
            if (want_samples.size() == 0) $fatal(1, "decoder: more samples than expected");
            want = want_samples.pop_front();
            if (o_data !== want) begin
                $fatal(1, "decoder: six=%0d channels=%b sample %0d: %h, not %h", six, channels,
                       got, o_data, want);
            end
            if (got == 0) first_at <= now;
            last_at <= now;
            got <= got + 1;
        end
    end

    // kind = KINDS: random bytes
    task automatic decode(input logic s, input logic [1:0] ch, input int kind, input int duty,
                          input int out_duty);
        automatic int nch = ch == 2'b11 ? 2 : 1;
        automatic int bytes = 2 * (s ? 600 : 264);
        automatic int n = 2 * (s ? 384 : 128) / nch;
        automatic byte unsigned stream[$];

        @(posedge clk);
        rst <= 1;
        six <= s;
        channels <= ch;
        ready_duty <= out_duty;
        got <= 0;
        repeat (4) @(posedge clk);
        for (int d = 0; d < 3; d++) begin
            ref_clear();
            if (kind == KINDS) begin
                for (int j = 0; j < bytes; j++) begin
                    // The prediction has to restart where the reference does
                    ref_put_byte(j < bytes / n * 32 && j % (s ? 25 : 33) == 0 ?
                                 32'h40 | $urandom_range(255) : $urandom_range(255));
                end
            end else begin
                for (int j = 0; j < n; j++) begin
                    for (int c = 0; c < nch; c++) begin
                        ref_put_sample(c, signal(kind, 2 * c, d * n + j, 32767),
                                       signal(kind, 2 * c + 1, d * n + j, 32767));
                    end
                end
                void'(ref_encode(s ? 6 : 8, nch));
            end
            if (ref_decode(s ? 6 : 8, nch) != n) $fatal(1, "reference: wrong length");
            for (int j = 0; j < bytes; j++) stream.push_back(8'(ref_byte(j)));
            for (int j = 0; j < n; j++) begin
                automatic logic [3:0][15:0] v = '0;
                for (int c = 0; c < nch; c++) begin
                    v[2*(ch == 2'b10 ? 1 : c)]   = 16'(ref_sample(c, 2 * j));
                    v[2*(ch == 2'b10 ? 1 : c)+1] = 16'(ref_sample(c, 2 * j + 1));
                end
                want_samples.push_back(v);
            end
        end
        rst <= 0;
        while (stream.size() != 0) begin
            while ($urandom_range(99) >= duty) begin
                d_valid <= 0;
                @(posedge clk);
            end
            d_valid <= 1;
            for (int i = 0; i < 8; i++) d_data[8*i+:8] <= stream.pop_front();
            @(posedge clk);
            while (!d_ready) @(posedge clk);
        end
        d_valid <= 0;
        d_data <= '0;
        while (want_samples.size() != 0) @(posedge clk);
        @(posedge clk);
        #1 if (busy) $fatal(1, "decoder: busy without samples");
        if (duty == 100 && out_duty == 100 && last_at - first_at != 3 * n - 1) begin
            $fatal(1, "decoder: %0d samples took %0d clocks", 3 * n, last_at - first_at + 1);
        end
    endtask

    initial begin
        for (int s = 0; s < 2; s++) begin
            for (int ch = 1; ch < 4; ch++) begin
                for (int kind = 0; kind < KINDS; kind++) begin
                    encode(1'(s), 2'(ch), s != 0 ? 2 : 5, kind, 100);
                    encode(1'(s), 2'(ch), 1, kind, 60);
                end
                encode(1'(s), 2'(ch), s != 0 ? 14 : 33, 6, 100);  // the longest datagrams
                for (int kind = 0; kind <= KINDS; kind++) begin
                    decode(1'(s), 2'(ch), kind, 100, 100);
                    decode(1'(s), 2'(ch), kind, 60, 100);
                    decode(1'(s), 2'(ch), kind, 100, 50);
                end
            end
        end
        $display("PASS tb_adlns");
        $finish;
    end

    initial begin
        #100ms;
        $fatal(1, "timeout");
    end
endmodule
