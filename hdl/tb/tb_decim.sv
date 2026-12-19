// SPDX-License-Identifier: BSD-2-Clause
// pd_decim_chain: gain, ripple, alias rejection, SNR and DC bias for every factor, the same
// result for dense, bursty and random input, saturation and a clean restart.
`timescale 1ns / 1ps
module tb_decim;
    localparam int N = 2048;       // coherent analysis window, output samples
    localparam int SETTLE = 64;    // outputs dropped while the filters fill
    localparam int TOTAL = N + SETTLE;
    localparam real PI = 3.14159265358979323846;

    typedef enum {DENSE, BURST, RANDOM} pattern_t;
    typedef enum {TONES, SQUARE, CONST} source_t;

    logic clk = 0;
    always #8.138ns clk = ~clk;

    logic             rst = 1;
    logic [1:0]       log2_factor = 0;
    logic             in_valid = 0;
    logic [3:0][15:0] in_data = '0;
    logic             out_valid;
    logic [3:0][15:0] out_data;

    pd_decim_chain dut (.*);

    // Frequencies in cycles per output sample, amplitudes in LSB of 12 bits
    real f1[4], a1[4], f2[4], a2[4];
    int  level[4];
    int  captured[4][TOTAL];
    int  saved[4][TOTAL];
    int  got;

    function automatic logic [15:0] source(source_t kind, int rail, int n, int factor);
        real x;
        int  v;
        case (kind)
            TONES: x = a1[rail] * $sin(2.0 * PI * f1[rail] * n / factor + 0.3 * rail)
                       + a2[rail] * $cos(2.0 * PI * f2[rail] * n / factor + 0.7);
            SQUARE: x = (n / (32 * factor)) % 2 == 0 ? 2047.0 : -2048.0;
            default: x = level[rail];
        endcase
        v = int'(x);
        if (v > 2047) v = 2047;
        if (v < -2048) v = -2048;
        return 16'(v);
    endfunction

    always @(posedge clk) begin
        if (out_valid && !rst) begin
            for (int r = 0; r < 4; r++) begin
                if (got < TOTAL) captured[r][got] = int'(signed'(out_data[r]));
                if (log2_factor != 0
                    && (signed'(out_data[r]) > 2047 || signed'(out_data[r]) < -2048))
                    $fatal(1, "more than 12 bits: %0d", signed'(out_data[r]));
            end
            got++;
        end
    end

    task automatic run(int log2, pattern_t pattern, source_t kind, int outputs = TOTAL);
        int n, factor, cycle;
        bit take;
        factor = 1 << log2;
        // The previous run may stop in the middle of an input pair
        repeat ($urandom_range(3)) begin
            @(negedge clk);
            in_valid = 1;
        end
        @(negedge clk);
        rst = 1;
        in_valid = 0;
        log2_factor = 2'(log2);
        repeat (3) @(negedge clk);
        rst = 0;
        got = 0;
        n = 0;
        cycle = 0;
        while (n < outputs * factor) begin
            case (pattern)
                DENSE: take = 1;
                BURST: take = cycle % 11 < 8;
                default: take = $urandom_range(2) != 0;
            endcase
            cycle++;
            in_valid = take;
            for (int r = 0; r < 4; r++) begin
                in_data[r] = take ? source(kind, r, n, factor) : 16'($urandom);
            end
            if (take) n++;
            @(negedge clk);
        end
        in_valid = 0;
        repeat (64) @(negedge clk);
        if (got != outputs)
            $fatal(1, "factor %0d: %0d outputs, expected %0d", factor, got, outputs);
    endtask

    // Least squares amplitude of a coherent tone
    function automatic void correlate(int rail, real f, output real c, output real s);
        c = 0.0;
        s = 0.0;
        for (int i = 0; i < N; i++) begin
            c += captured[rail][SETTLE+i] * $cos(2.0 * PI * f * i);
            s += captured[rail][SETTLE+i] * $sin(2.0 * PI * f * i);
        end
        c = 2.0 * c / N;
        s = 2.0 * s / N;
    endfunction

    function automatic real amplitude(int rail, real f);
        real c, s;
        correlate(rail, f, c, s);
        return $sqrt(c * c + s * s);
    endfunction

    function automatic real residual_rms(int rail, real fa, real fb);
        real ca, sa, cb, sb, e, sum;
        correlate(rail, fa, ca, sa);
        correlate(rail, fb, cb, sb);
        sum = 0.0;
        for (int i = 0; i < N; i++) begin
            e = captured[rail][SETTLE+i]
                - ca * $cos(2.0 * PI * fa * i) - sa * $sin(2.0 * PI * fa * i)
                - cb * $cos(2.0 * PI * fb * i) - sb * $sin(2.0 * PI * fb * i);
            sum += e * e;
        end
        return $sqrt(sum / N);
    endfunction

    function automatic real mean(int rail);
        real sum;
        sum = 0.0;
        for (int i = 0; i < N; i++) sum += captured[rail][SETTLE+i];
        return sum / N;
    endfunction

    function automatic real db(real x);
        return 20.0 * $log10(x + 1.0e-12);
    endfunction

    function automatic real fold(real f);
        real g;
        g = f - $floor(f);
        return g > 0.5 ? 1.0 - g : g;
    endfunction

    real gain_min, gain_max, alias_max, snr_min, bias_max;

    task automatic check_response(int log2);
        int  factor, span, k;
        real g, rms;
        factor = 1 << log2;
        gain_min = 1000.0;
        gain_max = -1000.0;
        alias_max = -1000.0;
        snr_min = 1000.0;
        bias_max = 0.0;

        // Passband, up to exactly 0.4 of the output rate
        for (int step = 0; step < 6; step++) begin
            for (int r = 0; r < 4; r++) begin
                k = 7 + ((step * 4 + r) * (N * 4 / 10 - 7)) / 23;
                f1[r] = real'(k) / N;
                a1[r] = 1900.0;
                f2[r] = 0.0;
                a2[r] = 0.0;
            end
            run(log2, BURST, TONES);
            for (int r = 0; r < 4; r++) begin
                g = db(amplitude(r, f1[r]) / a1[r]);
                if (g < gain_min) gain_min = g;
                if (g > gain_max) gain_max = g;
                rms = residual_rms(r, f1[r], f1[r] + 3.0 / N);
                g = db(a1[r] / $sqrt(2.0) / rms);
                if (g < snr_min) snr_min = g;
            end
        end

        // Stopband, from 0.6 of the output rate to half of the input rate. The tone in the
        // passband keeps the quantiser linear, so that aliases far below 1 LSB are measurable.
        span = N * factor / 2 - N * 6 / 10 - 1;
        for (int step = 0; step < 8 && log2 > 0; step++) begin
            for (int r = 0; r < 4; r++) begin
                f1[r] = real'(211 + 2 * r) / N;
                a1[r] = 900.0;
                k = N * 6 / 10 + 1 + ((step * 4 + r) * (span - 3)) / 31;
                while (k % N == 211 + 2 * r || N - k % N == 211 + 2 * r || k % N == 0) k++;
                f2[r] = real'(k) / N;
                a2[r] = 1100.0;
            end
            run(log2, DENSE, TONES);
            for (int r = 0; r < 4; r++) begin
                g = db(amplitude(r, fold(f2[r])) / a2[r]);
                if (g > alias_max) alias_max = g;
            end
        end

        // DC bias of the rounding, with a signal of a few LSB
        for (int r = 0; r < 4; r++) begin
            f1[r] = real'(101 + 64 * r) / N;
            a1[r] = 5.3 + r;
            f2[r] = real'(37 + 16 * r) / N;
            a2[r] = 3.1;
        end
        run(log2, RANDOM, TONES);
        for (int r = 0; r < 4; r++) begin
            g = mean(r);
            if (g < 0.0) g = -g;
            if (g > bias_max) bias_max = g;
        end

        $display("decim x%0d: gain %.4f..%.4f dB, SNR %.1f dB, bias %.4f LSB",
                 factor, gain_min, gain_max, snr_min, bias_max);
        if (log2 > 0) $display("decim x%0d: worst alias %.1f dB", factor, alias_max);
        if (gain_max - gain_min > 0.05 || gain_max > 0.05 || gain_min < -0.05)
            $fatal(1, "passband");
        if (alias_max > -70.0) $fatal(1, "stopband");
        if (snr_min < 69.0) $fatal(1, "SNR");
        if (bias_max > 0.01) $fatal(1, "DC bias");
    endtask

    task automatic check_timing(int log2);
        for (int r = 0; r < 4; r++) begin
            f1[r] = 0.0371 * (r + 1);
            a1[r] = 1500.0;
            f2[r] = 0.71;
            a2[r] = 400.0;
        end
        run(log2, DENSE, TONES);
        saved = captured;
        run(log2, BURST, TONES);
        if (saved != captured) $fatal(1, "x%0d: bursts change the result", 1 << log2);
        run(log2, RANDOM, TONES);
        if (saved != captured) $fatal(1, "x%0d: random valid changes the result", 1 << log2);
    endtask

    task automatic check_limits(int log2);
        int high, low, expected;
        static int levels[8] = '{2047, -2048, 1, -1, 0, 1000, -777, 5};
        run(log2, DENSE, SQUARE);
        high = 0;
        low = 0;
        for (int i = SETTLE; i < TOTAL; i++) begin
            if (captured[0][i] == 2047) high++;
            if (captured[0][i] == -2048) low++;
            if (i > SETTLE && captured[0][i] * captured[0][i-1] < 0) begin
                // A wrapped overshoot would show up as a pair of sign changes within a few samples
                for (int j = 1; j < 12 && i + j < TOTAL; j++) begin
                    if (captured[0][i+j] * captured[0][i] < 0) $fatal(1, "wrap at full scale");
                end
            end
        end
        if (high < 100 || low < 100) $fatal(1, "full scale is not reached: %0d %0d", high, low);

        // Unity DC gain, exact to the last bit; then a restart must not replay history
        for (int set = 0; set < 2; set++) begin
            for (int r = 0; r < 4; r++) level[r] = levels[set*4+r];
            run(log2, BURST, CONST);
            for (int r = 0; r < 4; r++) begin
                expected = level[r];
                for (int i = SETTLE; i < TOTAL; i++) begin
                    if (captured[r][i] != expected)
                        $fatal(1, "DC %0d became %0d", expected, captured[r][i]);
                end
            end
        end
        for (int r = 0; r < 4; r++) level[r] = 0;
        run(log2, DENSE, CONST, 100);
        for (int r = 0; r < 4; r++) begin
            for (int i = 0; i < 100; i++) begin
                if (captured[r][i] != 0) $fatal(1, "history survives the reset");
            end
        end
    endtask

    initial begin
        for (int log2 = 0; log2 < 4; log2++) begin
            check_response(log2);
            check_timing(log2);
            check_limits(log2);
        end

        // Factor 1 passes all 16 bits in the same clock
        @(negedge clk);
        log2_factor = 0;
        repeat (1000) begin
            in_valid = $urandom_range(1) != 0;
            in_data = {$urandom, $urandom};
            #1ns;
            if (out_valid != in_valid || out_data != in_data) $fatal(1, "factor 1 is not a wire");
            @(negedge clk);
        end
        $display("PASS tb_decim");
        $finish;
    end

    initial begin
        #100ms;
        $fatal(1, "timeout");
    end
endmodule
