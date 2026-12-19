// SPDX-License-Identifier: BSD-2-Clause
// pd_interp_chain: gain, ripple, image rejection, SNR and DC bias for every factor, one output
// per clock, the same result under random backpressure, saturation and a clean restart.
`timescale 1ns / 1ps
module tb_interp;
    localparam int N = 2048;       // coherent analysis window, output samples
    localparam int SETTLE = 512;   // outputs dropped while the filters fill
    localparam int TOTAL = N + SETTLE;
    localparam real PI = 3.14159265358979323846;

    typedef enum {TONE, SQUARE, CONST, WORST} source_t;

    logic clk = 0;
    always #8.138ns clk = ~clk;

    logic             rst = 1;
    logic [1:0]       log2_factor = 0;
    logic             in_valid = 0, in_ready;
    logic [3:0][15:0] in_data = '0;
    logic             out_valid, out_ready = 0;
    logic [3:0][15:0] out_data;

    pd_interp_chain dut (.*);

    // Frequency in cycles per output sample
    real f[4], a[4];
    int  level[4];
    int  captured[4][TOTAL];
    int  saved[4][TOTAL];
    int  got, sent, gaps;
    int  in_pct = 0, out_pct = 0;
    source_t kind;

    function automatic logic [15:0] source(int rail, int n, int factor);
        real x;
        int  v;
        case (kind)
            TONE: x = a[rail] * $sin(2.0 * PI * f[rail] * n * factor + 0.3 * rail);
            SQUARE: x = (n / 32) % 2 == 0 ? 32767.0 : -32768.0;
            // The signs of the 24 side taps, zeros around them: the highest sum of the filter
            WORST: begin
                v = n < 112 ? 111 - n : n - 112;
                x = v >= 12 ? 0.0 : v % 2 == rail % 2 ? 32767.0 : -32768.0;
            end
            default: x = level[rail];
        endcase
        v = int'(x);
        return 16'(v);
    endfunction

    logic             stalled = 0;
    logic [3:0][15:0] stalled_data;

    always @(posedge clk) begin
        if (!rst) begin
            if (in_valid && in_ready) sent++;
            if (stalled && (!out_valid || out_data != stalled_data))
                $fatal(1, "output changed while it was not taken");
            stalled      <= out_valid && !out_ready;
            stalled_data <= out_data;
            if (out_valid && out_ready) begin
                for (int r = 0; r < 4; r++) begin
                    if (got < TOTAL) captured[r][got] = int'(signed'(out_data[r]));
                end
                got++;
            end
            if (out_ready && !out_valid && got > 0) gaps++;
        end else begin
            stalled <= 0;
        end
    end

    task automatic run(int log2, int in_percent, int out_percent, int outputs = TOTAL);
        int factor;
        bit taken;
        factor = 1 << log2;
        taken = 0;
        in_pct = in_percent;
        out_pct = out_percent;
        @(negedge clk);
        rst = 1;
        in_valid = 0;
        out_ready = 0;
        log2_factor = 2'(log2);
        repeat (3) @(negedge clk);
        rst = 0;
        got = 0;
        sent = 0;
        gaps = 0;
        while (got < outputs) begin
            // Once offered, a sample stays until it is taken
            if (!in_valid || taken) in_valid = $urandom_range(99) < in_pct;
            for (int r = 0; r < 4; r++) in_data[r] = source(r, sent, factor);
            out_ready = $urandom_range(99) < out_pct;
            @(posedge clk);
            taken = in_valid && in_ready;
            @(negedge clk);
        end
        in_valid = 0;
        out_ready = 0;
    endtask

    function automatic void correlate(int rail, real fr, output real c, output real s);
        c = 0.0;
        s = 0.0;
        for (int i = 0; i < N; i++) begin
            c += captured[rail][SETTLE+i] * $cos(2.0 * PI * fr * i);
            s += captured[rail][SETTLE+i] * $sin(2.0 * PI * fr * i);
        end
        c = 2.0 * c / N;
        s = 2.0 * s / N;
    endfunction

    function automatic real amplitude(int rail, real fr);
        real c, s;
        correlate(rail, fr, c, s);
        return $sqrt(c * c + s * s);
    endfunction

    function automatic real power(int rail);
        real sum;
        sum = 0.0;
        for (int i = 0; i < N; i++) sum += real'(captured[rail][SETTLE+i]) ** 2;
        return sum / N;
    endfunction

    function automatic real db(real x);
        return 20.0 * $log10(x + 1.0e-12);
    endfunction

    function automatic real mean(int rail);
        real sum;
        sum = 0.0;
        for (int i = 0; i < N; i++) sum += captured[rail][SETTLE+i];
        return sum / N;
    endfunction

    task automatic check_response(int log2);
        int  factor, k;
        real g, tone, images, image_max, gain_min, gain_max, snr_min, bias_max;
        factor = 1 << log2;
        gain_min = 1000.0;
        gain_max = -1000.0;
        image_max = -1000.0;
        snr_min = 1000.0;
        bias_max = 0.0;
        kind = TONE;

        // Up to exactly 0.4 of the input rate
        for (int step = 0; step < 6; step++) begin
            for (int r = 0; r < 4; r++) begin
                k = 5 + ((step * 4 + r) * (N * 4 / 10 / factor - 5)) / 23;
                f[r] = real'(k) / N;
                a[r] = 30000.0;
            end
            run(log2, 100, 100);
            for (int r = 0; r < 4; r++) begin
                tone = amplitude(r, f[r]);
                g = db(tone / a[r]);
                if (g < gain_min) gain_min = g;
                if (g > gain_max) gain_max = g;
                images = 0.0;
                for (int m = 1; m <= factor / 2; m++) begin
                    for (int side = -1; side <= 1; side += 2) begin
                        real fi;
                        fi = real'(m) / factor + side * f[r];
                        if (fi < 0.5) begin
                            g = amplitude(r, fi);
                            images += g * g / 2.0;
                            if (db(g / a[r]) > image_max) image_max = db(g / a[r]);
                        end
                    end
                end
                g = 10.0 * $log10(tone * tone / 2.0 / (power(r) - tone * tone / 2.0 - images));
                if (g < snr_min) snr_min = g;
            end
        end

        for (int r = 0; r < 4; r++) begin
            f[r] = real'(3 + 8 * r) / N;
            a[r] = 5.3 + r;
        end
        run(log2, 100, 100);
        for (int r = 0; r < 4; r++) begin
            g = mean(r);
            if (g < 0.0) g = -g;
            if (g > bias_max) bias_max = g;
        end

        $display("interp x%0d: gain %.4f..%.4f dB, SNR %.1f dB, bias %.4f LSB",
                 factor, gain_min, gain_max, snr_min, bias_max);
        if (log2 > 0) $display("interp x%0d: worst image %.1f dB", factor, image_max);
        if (gain_max - gain_min > 0.05 || gain_max > 0.05 || gain_min < -0.05)
            $fatal(1, "passband");
        if (log2 > 0 && image_max > -70.0) $fatal(1, "images");
        if (snr_min < 90.0) $fatal(1, "SNR");
        if (bias_max > 0.05) $fatal(1, "DC bias");
    endtask

    task automatic check_flow(int log2);
        int factor;
        factor = 1 << log2;
        kind = TONE;
        for (int r = 0; r < 4; r++) begin
            f[r] = 0.0371 * (r + 1) / factor;
            a[r] = 20000.0;
        end
        run(log2, 100, 100);
        if (gaps != 0) $fatal(1, "x%0d: %0d gaps at full rate", factor, gaps);
        if (sent > got / factor + 64) $fatal(1, "x%0d: took %0d for %0d", factor, sent, got);
        saved = captured;
        for (int pass = 0; pass < 6; pass++) begin
            static int rate[6] = '{5, 30, 50, 70, 90, 97};
            run(log2, 100, rate[pass]);
            if (saved != captured) $fatal(1, "x%0d: backpressure changes the result", factor);
            if (gaps != 0) $fatal(1, "x%0d: %0d gaps under backpressure", factor, gaps);
            run(log2, rate[pass], 60);
            if (saved != captured) $fatal(1, "x%0d: a slow source changes the result", factor);
        end
    endtask

    task automatic check_limits(int log2);
        int high, low;
        static int levels[8] = '{32767, -32768, 1, -1, 0, 12345, -777, 5};
        kind = SQUARE;
        run(log2, 100, 100);
        high = 0;
        low = 0;
        for (int i = SETTLE + 1; i < TOTAL; i++) begin
            if (captured[0][i] == 32767) high++;
            if (captured[0][i] == -32768) low++;
            if (longint'(captured[0][i]) * captured[0][i-1] < 0) begin
                // A wrapped overshoot would show up as a pair of sign changes
                for (int j = 1; j < 12 * (1 << log2) && i + j < TOTAL; j++) begin
                    if (longint'(captured[0][i+j]) * captured[0][i] < 0)
                        $fatal(1, "wrap at full scale");
                end
            end
        end
        if (high < 100 || low < 100) $fatal(1, "full scale is not reached: %0d %0d", high, low);

        // 2.24 times full scale does not fit into the filter output: it must clip, not wrap
        if (log2 == 1) begin
            kind = WORST;
            run(log2, 100, 100, 400);
            for (int r = 0; r < 4; r++) begin
                if (captured[r][2*123] != (r % 2 == 0 ? 32767 : -32768))
                    $fatal(1, "the highest filter sum became %0d", captured[r][2*123]);
            end
        end

        kind = CONST;
        for (int set = 0; set < 2; set++) begin
            for (int r = 0; r < 4; r++) level[r] = levels[set*4+r];
            run(log2, 100, 100);
            for (int r = 0; r < 4; r++) begin
                for (int i = SETTLE; i < TOTAL; i++) begin
                    if (captured[r][i] != level[r])
                        $fatal(1, "DC %0d became %0d", level[r], captured[r][i]);
                end
            end
        end
        for (int r = 0; r < 4; r++) level[r] = 0;
        run(log2, 100, 100, 600);
        for (int r = 0; r < 4; r++) begin
            for (int i = 0; i < 600; i++) begin
                if (captured[r][i] != 0) $fatal(1, "history survives the reset");
            end
        end
    endtask

    initial begin
        for (int log2 = 0; log2 < 4; log2++) begin
            check_response(log2);
            check_flow(log2);
            check_limits(log2);
        end

        // Factor 1 is a wire in both directions
        rst = 1;
        log2_factor = 0;
        repeat (1000) begin
            @(negedge clk);
            in_valid = $urandom_range(1) != 0;
            out_ready = $urandom_range(1) != 0;
            in_data = {$urandom, $urandom};
            #1ns;
            if (out_valid != in_valid || out_data != in_data || in_ready != out_ready)
                $fatal(1, "factor 1 is not a wire");
        end
        $display("PASS tb_interp");
        $finish;
    end

    initial begin
        #100ms;
        $fatal(1, "timeout: x%0d, sent %0d, got %0d, in %0d%%, out %0d%%",
               1 << log2_factor, sent, got, in_pct, out_pct);
    end
endmodule
