// SPDX-License-Identifier: BSD-2-Clause
// Free-running mailbox: keeps copying src_data into the dst_clk domain, always as a coherent
// snapshot. dst_update pulses with every new value. If one clock stops, dst_data keeps the
// last value. constr/pluto_direct_cdc.xdc finds the crossing by the register name cdc_hold.
module pd_bus_cdc #(
    parameter int               WIDTH = 32,
    parameter logic [WIDTH-1:0] INIT  = '0
) (
    input  logic             src_clk,
    input  logic [WIDTH-1:0] src_data,
    input  logic             dst_clk,
    output logic [WIDTH-1:0] dst_data,
    output logic             dst_update
);
    logic [WIDTH-1:0] cdc_hold = INIT;
    logic             src_req = 1'b0;
    logic             src_ack;
    logic             dst_req;
    logic             dst_ack = 1'b0;
    logic [WIDTH-1:0] dst_q = INIT;
    logic             dst_update_q = 1'b0;

    assign dst_data   = dst_q;
    assign dst_update = dst_update_q;

    pd_sync u_sync_ack (.clk(src_clk), .d(dst_ack), .q(src_ack));
    pd_sync u_sync_req (.clk(dst_clk), .d(src_req), .q(dst_req));

    always_ff @(posedge src_clk) begin
        if (src_ack == src_req) begin
            cdc_hold <= src_data;
            src_req  <= ~src_req;
        end
    end

    always_ff @(posedge dst_clk) begin
        dst_update_q <= 1'b0;
        if (dst_req != dst_ack) begin
            dst_q        <= cdc_hold;
            dst_ack      <= dst_req;
            dst_update_q <= 1'b1;
        end
    end
endmodule
