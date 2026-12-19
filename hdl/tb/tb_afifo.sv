// SPDX-License-Identifier: BSD-2-Clause
// pd_afifo, pd_bus_cdc and pd_pulse_sync: order, levels, full rate and unrelated clocks.
`timescale 1ns / 1ps
module tb_afifo;
    localparam int DEPTH = 64;
    localparam int N = 20000;

    logic w_clk = 0, r_clk = 0;
    realtime w_half = 4.0ns, r_half = 8.138ns;
    always #(w_half) w_clk = ~w_clk;
    always #(r_half) r_clk = ~r_clk;

    logic w_en = 0, w_full, r_ready = 0, r_valid;
    logic [31:0] w_data = 0, r_data;
    logic [6:0] w_level, r_level;

    pd_afifo #(.WIDTH(32), .DEPTH(DEPTH)) dut (.*);

    logic [47:0] bus_src = 0, bus_dst;
    logic bus_upd;
    pd_bus_cdc #(.WIDTH(48)) u_bus (
        .src_clk(w_clk), .src_data(bus_src), .dst_clk(r_clk), .dst_data(bus_dst),
        .dst_update(bus_upd));
    always @(posedge w_clk) bus_src <= {3{bus_src[15:0] + 16'd1}};
    always @(posedge r_clk) begin
        if (bus_dst[15:0] != bus_dst[31:16] || bus_dst[15:0] != bus_dst[47:32])
            $fatal(1, "torn bus value %h", bus_dst);
    end

    logic p_src = 0, p_dst;
    int p_sent = 0, p_got = 0;
    pd_pulse_sync u_pulse (.src_clk(w_clk), .src_pulse(p_src), .dst_clk(r_clk), .dst_pulse(p_dst));
    always @(posedge r_clk) if (p_dst) p_got++;

    int wr = 0, rd = 0, full_seen = 0;
    int w_pct = 100, r_pct = 100;

    always @(posedge w_clk) begin
        if (w_en && !w_full) wr++;
        if (w_full) full_seen++;
        if (int'(w_level) < wr - rd - 8) $fatal(1, "w_level too low");
        w_en   <= wr < N && $urandom_range(99) < w_pct;
        w_data <= wr;
    end
    always @(posedge r_clk) begin
        if (r_valid && r_ready) begin
            if (r_data != rd) $fatal(1, "got %0d, expected %0d", r_data, rd);
            rd++;
        end
        r_ready <= $urandom_range(99) < r_pct;
    end

    task automatic run(realtime wh, realtime rh, int wp, int rp);
        w_half = wh;
        r_half = rh;
        w_pct = wp;
        r_pct = rp;
        wr = 0;
        rd = 0;
        wait (rd == N);
        repeat (20) @(posedge r_clk);
        if (r_valid || r_level != 0) $fatal(1, "not empty at the end");
    endtask

    initial begin
        run(4.0ns, 8.138ns, 100, 100);
        run(8.138ns, 4.0ns, 100, 100);
        run(4.0ns, 4.001ns, 70, 60);
        run(5.0ns, 4.0ns, 100, 30);
        if (full_seen == 0) $fatal(1, "never full");
        repeat (50) begin
            @(posedge w_clk) p_src <= 1;
            @(posedge w_clk) p_src <= 0;
            p_sent++;
            repeat (12) @(posedge w_clk);
        end
        #200;
        if (p_sent != p_got) $fatal(1, "pulses: sent %0d, got %0d", p_sent, p_got);
        $display("PASS tb_afifo");
        $finish;
    end
    initial #20ms $fatal(1, "timeout");
endmodule
