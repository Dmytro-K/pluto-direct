// SPDX-License-Identifier: BSD-2-Clause
// Two-stage synchroniser. WIDTH > 1 only for Gray codes and quasi-static values.
// constr/pluto_direct_cdc.xdc finds the first stage by the register name sync_meta.
module pd_sync #(
    parameter int               WIDTH = 1,
    parameter logic [WIDTH-1:0] INIT  = '0
) (
    input  logic             clk,
    input  logic [WIDTH-1:0] d,
    output logic [WIDTH-1:0] q
);
    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] sync_meta = INIT;
    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] sync_out = INIT;

    always_ff @(posedge clk) begin
        sync_meta <= d;
        sync_out  <= sync_meta;
    end

    assign q = sync_out;
endmodule
