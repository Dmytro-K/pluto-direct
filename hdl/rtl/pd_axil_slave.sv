// SPDX-License-Identifier: BSD-2-Clause
// AXI4-Lite slave to a plain register bus of 32-bit words.
//
// AW and W are taken independently, in any order. wr_en is a one-cycle strobe; the register
// file must have the new value in the next cycle, which is the first one with bvalid = 1.
// rd_data is combinational from rd_addr. A read whose address was accepted after the write
// response therefore always sees the effect of that write. Every response is OKAY: a bus error
// would only turn a driver bug into a kernel oops. The protection signals are not needed.
module pd_axil_slave #(
    parameter int ADDR_WIDTH = 12
) (
    input  logic                  clk,
    input  logic                  rst,

    input  logic [ADDR_WIDTH-1:0] s_axi_awaddr,
    input  logic                  s_axi_awvalid,
    output logic                  s_axi_awready,
    input  logic [31:0]           s_axi_wdata,
    input  logic [3:0]            s_axi_wstrb,
    input  logic                  s_axi_wvalid,
    output logic                  s_axi_wready,
    output logic [1:0]            s_axi_bresp,
    output logic                  s_axi_bvalid,
    input  logic                  s_axi_bready,
    input  logic [ADDR_WIDTH-1:0] s_axi_araddr,
    input  logic                  s_axi_arvalid,
    output logic                  s_axi_arready,
    output logic [31:0]           s_axi_rdata,
    output logic [1:0]            s_axi_rresp,
    output logic                  s_axi_rvalid,
    input  logic                  s_axi_rready,

    output logic                  wr_en,
    output logic [ADDR_WIDTH-1:2] wr_addr,
    output logic [31:0]           wr_data,
    output logic [3:0]            wr_strb,
    output logic [ADDR_WIDTH-1:2] rd_addr,
    input  logic [31:0]           rd_data
);
    // The ready registers are low in reset and while the holding register is occupied.
    logic aw_ready = 1'b0;
    logic aw_held = 1'b0;
    logic w_ready = 1'b0;
    logic w_held = 1'b0;
    logic ar_ready = 1'b0;
    logic ar_held = 1'b0;
    logic b_valid = 1'b0;
    logic r_valid = 1'b0;
    logic rd_en;

    logic unused_addr_lsb;
    assign unused_addr_lsb = ^{s_axi_awaddr[1:0], s_axi_araddr[1:0]};

    assign s_axi_awready = aw_ready;
    assign s_axi_wready  = w_ready;
    assign s_axi_arready = ar_ready;
    assign s_axi_bvalid  = b_valid;
    assign s_axi_rvalid  = r_valid;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_rresp   = 2'b00;

    assign wr_en = aw_held && w_held && (!b_valid || s_axi_bready);
    assign rd_en = ar_held && (!r_valid || s_axi_rready);

    always_ff @(posedge clk) begin
        if (s_axi_awvalid && aw_ready) begin
            wr_addr  <= s_axi_awaddr[ADDR_WIDTH-1:2];
            aw_held  <= 1'b1;
            aw_ready <= 1'b0;
        end else if (wr_en || !aw_held) begin
            aw_held  <= 1'b0;
            aw_ready <= 1'b1;
        end

        if (s_axi_wvalid && w_ready) begin
            wr_data <= s_axi_wdata;
            wr_strb <= s_axi_wstrb;
            w_held  <= 1'b1;
            w_ready <= 1'b0;
        end else if (wr_en || !w_held) begin
            w_held  <= 1'b0;
            w_ready <= 1'b1;
        end

        if (wr_en) begin
            b_valid <= 1'b1;
        end else if (s_axi_bready) begin
            b_valid <= 1'b0;
        end

        if (s_axi_arvalid && ar_ready) begin
            rd_addr  <= s_axi_araddr[ADDR_WIDTH-1:2];
            ar_held  <= 1'b1;
            ar_ready <= 1'b0;
        end else if (rd_en || !ar_held) begin
            ar_held  <= 1'b0;
            ar_ready <= 1'b1;
        end

        if (rd_en) begin
            s_axi_rdata <= rd_data;
            r_valid     <= 1'b1;
        end else if (s_axi_rready) begin
            r_valid <= 1'b0;
        end

        if (rst) begin
            aw_ready <= 1'b0;
            aw_held  <= 1'b0;
            w_ready  <= 1'b0;
            w_held   <= 1'b0;
            ar_ready <= 1'b0;
            ar_held  <= 1'b0;
            b_valid  <= 1'b0;
            r_valid  <= 1'b0;
        end
    end
endmodule
