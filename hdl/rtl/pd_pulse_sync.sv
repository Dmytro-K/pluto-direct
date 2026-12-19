// SPDX-License-Identifier: BSD-2-Clause
// One-cycle pulse from src_clk to a one-cycle pulse in dst_clk. Source pulses must be at
// least three destination cycles apart.
module pd_pulse_sync (
    input  logic src_clk,
    input  logic src_pulse,
    input  logic dst_clk,
    output logic dst_pulse
);
    logic src_toggle = 1'b0;
    logic dst_toggle;
    logic dst_toggle_q = 1'b0;

    always_ff @(posedge src_clk) begin
        if (src_pulse) src_toggle <= ~src_toggle;
    end

    pd_sync u_sync (.clk(dst_clk), .d(src_toggle), .q(dst_toggle));

    always_ff @(posedge dst_clk) dst_toggle_q <= dst_toggle;
    assign dst_pulse = dst_toggle ^ dst_toggle_q;
endmodule
