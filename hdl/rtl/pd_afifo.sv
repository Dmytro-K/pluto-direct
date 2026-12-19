// SPDX-License-Identifier: BSD-2-Clause
// Asynchronous FIFO with Gray pointers and a show-ahead (valid/ready) read port.
//
// There is no reset: a reset would reach the two sides through separate synchronisers. To
// empty the FIFO, stop the writer, wait for the last pointer to cross (4 read clocks after a
// synchronised "stopped" flag is enough) and read until r_level is 0: r_valid is also low while
// words are on their way from the RAM.
//
// w_level is the number of words written and not yet known to be read (never too low),
// r_level the number of words the read side can still take (never too high).
module pd_afifo #(
    parameter int    WIDTH     = 64,
    parameter int    DEPTH     = 4096,     // power of 2
    /* verilator lint_off UNUSEDPARAM */
    parameter        RAM_STYLE = "block",  // untyped: Vivado takes no string in an attribute
    /* verilator lint_on UNUSEDPARAM */
    parameter int    RD_LAT    = 2         // RAM read latency: 1, or 2 with an output register
) (
    input  logic                   w_clk,
    input  logic                   w_en,     // ignored while w_full
    input  logic [WIDTH-1:0]       w_data,
    output logic                   w_full,
    output logic [$clog2(DEPTH):0] w_level,

    input  logic                   r_clk,
    input  logic                   r_ready,
    output logic                   r_valid,
    output logic [WIDTH-1:0]       r_data,
    output logic [$clog2(DEPTH):0] r_level
);
    localparam int AW = $clog2(DEPTH);
    localparam int OD = 4;  // output stage depth, enough for RD_LAT <= 2 at one word per clock

    typedef logic [AW:0] ptr_t;

    initial begin
        if (DEPTH != (1 << AW) || RD_LAT < 1 || RD_LAT > 2) $fatal(1, "pd_afifo: bad parameters");
    end

    function automatic ptr_t to_gray(ptr_t b);
        return b ^ (b >> 1);
    endfunction

    function automatic ptr_t to_bin(ptr_t g);
        ptr_t b;
        b[AW] = g[AW];
        for (int i = AW - 1; i >= 0; i--) b[i] = b[i+1] ^ g[i];
        return b;
    endfunction

    (* ram_style = RAM_STYLE *) logic [WIDTH-1:0] mem[DEPTH];

    // Write side
    ptr_t w_bin = '0;
    ptr_t w_gray = '0;
    ptr_t r_gray = '0;  // read pointer, driven by the read side
    ptr_t w_rgray;
    ptr_t w_rbin = '0;
    logic w_go;

    pd_sync #(.WIDTH(AW + 1)) u_sync_rgray (.clk(w_clk), .d(r_gray), .q(w_rgray));

    assign w_level = w_bin - w_rbin;
    assign w_full  = w_level[AW];
    assign w_go    = w_en && !w_full;

    always_ff @(posedge w_clk) begin
        w_rbin <= to_bin(w_rgray);
        if (w_go) begin
            w_bin  <= w_bin + 1'b1;
            w_gray <= to_gray(w_bin + 1'b1);
        end
    end

    always_ff @(posedge w_clk) begin
        if (w_go) mem[w_bin[AW-1:0]] <= w_data;
    end

    // Read side: RAM -> latency pipeline -> small output stage
    ptr_t r_bin = '0;
    ptr_t r_wgray;
    ptr_t r_wbin = '0;
    logic r_issue;
    logic r_take;
    logic [RD_LAT-1:0] r_pipe = '0;
    logic [WIDTH-1:0] r_ram;
    logic [WIDTH-1:0] r_out;
    logic [WIDTH-1:0] stage[OD];
    logic [1:0] st_w = '0;
    logic [1:0] st_r = '0;
    logic [2:0] st_n = '0;    // words in the output stage
    logic [2:0] owed_n = '0;  // output stage plus latency pipeline

    pd_sync #(.WIDTH(AW + 1)) u_sync_wgray (.clk(r_clk), .d(w_gray), .q(r_wgray));

    assign r_valid = st_n != 0;
    assign r_data  = stage[st_r];
    assign r_take  = r_valid && r_ready;
    assign r_issue = (r_bin != r_wbin) && (owed_n < 3'(OD) || r_take);
    assign r_level = (r_wbin - r_bin) + (AW + 1)'(owed_n);

    always_ff @(posedge r_clk) begin
        r_wbin <= to_bin(r_wgray);
        if (r_issue) begin
            r_bin  <= r_bin + 1'b1;
            r_gray <= to_gray(r_bin + 1'b1);
        end
        r_pipe <= RD_LAT'({r_pipe, r_issue});
        owed_n <= owed_n + 3'(r_issue) - 3'(r_take);
        st_n   <= st_n + 3'(r_pipe[RD_LAT-1]) - 3'(r_take);
        if (r_pipe[RD_LAT-1]) begin
            stage[st_w] <= r_out;
            st_w        <= st_w + 1'b1;
        end
        if (r_take) st_r <= st_r + 1'b1;
    end

    always_ff @(posedge r_clk) r_ram <= mem[r_bin[AW-1:0]];

    if (RD_LAT == 2) begin : g_out_reg
        always_ff @(posedge r_clk) r_out <= r_ram;
    end else begin : g_no_out_reg
        assign r_out = r_ram;
    end
endmodule
