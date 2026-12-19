// SPDX-License-Identifier: BSD-2-Clause
// adf4001_refdet: a 10 MHz reference, half of it, wrong frequencies, noise and silence.
module tb_adf4001_refdet;
    timeunit 1ns;
    timeprecision 1ps;

    localparam int WINDOW_LOG2 = 10;
    localparam int WINDOW_NS = 25 << WINDOW_LOG2;

    logic        clk = 1'b0;
    logic        muxout = 1'b0;
    logic        present;
    logic [15:0] count;
    realtime     half_period = 0;  // of MUXOUT; 0: no signal
    logic        jitter = 1'b0;

    always #12.5 clk = !clk;

    always begin
        if (half_period == 0) #100;
        else begin
            #(jitter ? half_period * $urandom_range(1, 40) : half_period);
            muxout = !muxout;
        end
    end

    adf4001_refdet #(
        .WINDOW_LOG2(WINDOW_LOG2),
        .EXPECTED   (16'd256),
        .TOL        (16'd4),
        .GOOD_N     (6'd8),
        .BAD_N      (6'd4)
    ) dut (
        .clk    (clk),
        .muxout (muxout),
        .present(present),
        .count  (count)
    );

    task automatic drive(input string what, input realtime half, input logic noisy,
                         input logic expected);
        half_period = half;
        jitter      = noisy;
        #(15 * WINDOW_NS);
        for (int i = 0; i < 20; i++) begin
            if (present != expected)
                $fatal(1, "%s: present %0b, %0d edges", what, present, count);
            #(WINDOW_NS);
        end
    endtask

    initial begin
        drive("silence", 0, 1'b0, 1'b0);
        drive("10 MHz", 50, 1'b0, 1'b1);
        drive("silence after 10 MHz", 0, 1'b0, 1'b0);
        drive("5 MHz", 100, 1'b0, 1'b1);
        drive("9 MHz", 55.5, 1'b0, 1'b0);
        drive("10 MHz +0.5 %", 49.75, 1'b0, 1'b1);
        drive("13 MHz", 38.4, 1'b0, 1'b0);
        drive("noise", 20, 1'b1, 1'b0);
        // A few good windows are not enough yet
        half_period = 50;
        jitter      = 1'b0;
        #(5 * WINDOW_NS);
        if (present) $fatal(1, "present too early");
        drive("10 MHz after noise", 50, 1'b0, 1'b1);
        // A dropout of two windows is not a loss
        half_period = 0;
        #(2 * WINDOW_NS);
        half_period = 50;
        #(4 * WINDOW_NS);
        if (!present) $fatal(1, "lost after a short dropout");
        $display("PASS tb_adf4001_refdet");
        $finish;
    end
endmodule
