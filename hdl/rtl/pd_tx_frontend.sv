// SPDX-License-Identifier: BSD-2-Clause
// DAC side of the TX stream: player -> unpacker -> interpolator -> prefetch FIFO -> util_rfifo.
// With direct = 0 the DAC is fed by util_upack2 (IIO DMA) instead.
//
// util_rfifo has no flow control and never re-aligns its pointers while it runs, so every
// request gets exactly one response two clocks later, whatever the source has to offer. This
// includes the DMA path: util_upack2 gives no valid when the DMA is idle.
module pd_tx_frontend #(
    parameter int FIFO_AW       = 15,
    parameter int START_TIMEOUT = 1 << 19
) (
    input  logic             clk,
    input  logic             rst,
    input  logic             direct,       // 1: the DAC is fed from here, 0: by the DMA path
    input  logic             run,          // rising edge clears the state and the counters
    input  pd_pkg::fmt_t     format,
    input  logic             two_ch,
    input  logic             ch_sel,
    input  logic [1:0]       interp_log2,
    input  logic [FIFO_AW:0] start_level,  // words
    input  logic             fifo_valid,
    input  logic [63:0]      fifo_data,
    output logic             fifo_ready,   // run = 0 empties both FIFOs
    input  logic [FIFO_AW:0] fifo_level,
    input  logic             desc_valid,
    input  pd_pkg::tx_desc_t desc_data,
    output logic             desc_ready,
    input  logic             dac_req,      // util_rfifo din_valid_0
    output logic             dac_rsp_valid,
    output logic [3:0][15:0] dac_rsp_data,
    output logic             upack_rd_en,
    input  logic             upack_rd_valid,
    input  logic [3:0][15:0] upack_rd_data,
    output pd_pkg::tx_out_stats_t stats
);
    localparam int PRE_AW = 5;

    // Zero samples that push the end of a burst out of the interpolator: its impulse response
    // lasts 32 input samples at most, the rest covers what its pipeline holds.
    localparam logic [7:0] FLUSH_BYPASS = 8'd2;
    localparam logic [7:0] FLUSH_FILTER = 8'd64;

    logic             pipe_rst;
    logic             word_valid, word_ready;
    logic [63:0]      word_data;
    logic             codec;        // the words go to the ADLNS decoder
    logic             raw_ready, raw_valid, raw_busy;
    logic [3:0][15:0] raw_data;
    logic             dec_ready, dec_valid, dec_busy;
    logic [3:0][15:0] dec_data;
    logic             unp_valid, unp_busy;
    logic [3:0][15:0] unp_data;
    logic             flush_valid;
    logic             flt_in_valid, flt_in_ready;
    logic [3:0][15:0] flt_in_data;
    logic             flt_out_valid, flt_out_ready;
    logic [3:0][15:0] flt_out_data;

    // A flat word: Vivado builds no RAM from a multidimensional packed array
    (* ram_style = "distributed" *) logic [63:0] pre_mem[1 << PRE_AW];
    logic [PRE_AW:0] pre_w = '0;
    logic [PRE_AW:0] pre_r = '0;
    logic [PRE_AW:0] pre_n;
    logic            pre_valid, pre_pop;

    pd_tx_player #(
        .FIFO_AW(FIFO_AW),
        .START_TIMEOUT(START_TIMEOUT)
    ) u_player (
        .clk(clk),
        .rst(rst),
        .run(run),
        .start_level(start_level),
        .flush_len(interp_log2 == 0 ? FLUSH_BYPASS : FLUSH_FILTER),
        .fifo_valid(fifo_valid),
        .fifo_data(fifo_data),
        .fifo_ready(fifo_ready),
        .fifo_level(fifo_level),
        .desc_valid(desc_valid),
        .desc_data(desc_data),
        .desc_ready(desc_ready),
        .pipe_rst(pipe_rst),
        .word_valid(word_valid),
        .word_data(word_data),
        .word_ready(word_ready),
        .unpack_busy(unp_busy),
        .flush_valid(flush_valid),
        .flush_ready(flt_in_ready),
        .pre_valid(pre_valid),
        .pre_primed(pre_n[PRE_AW] || pre_n[PRE_AW-1]),
        .dac_ask(direct && dac_req),
        .pre_pop(pre_pop),
        .stats(stats)
    );

    pd_tx_unpack u_unpack (
        .clk(clk),
        .rst(pipe_rst),
        .format(format),
        .two_ch(two_ch),
        .ch_sel(ch_sel),
        .in_valid(word_valid && !codec),
        .in_ready(raw_ready),
        .in_data(word_data),
        .out_valid(raw_valid),
        .out_ready(flt_in_ready),
        .out_data(raw_data),
        .busy(raw_busy)
    );

    pd_adlns_dec u_adlns (
        .clk(clk),
        .rst(pipe_rst),
        .six(format == pd_pkg::FMT_AD6),
        .two_ch(two_ch),
        .ch_sel(ch_sel),
        .in_valid(word_valid && codec),
        .in_ready(dec_ready),
        .in_data(word_data),
        .out_valid(dec_valid),
        .out_ready(flt_in_ready),
        .out_data(dec_data),
        .busy(dec_busy)
    );

    assign codec      = format == pd_pkg::FMT_AD8 || format == pd_pkg::FMT_AD6;
    assign word_ready = codec ? dec_ready : raw_ready;
    assign unp_valid  = codec ? dec_valid : raw_valid;
    assign unp_data   = codec ? dec_data : raw_data;
    assign unp_busy   = codec ? dec_busy : raw_busy;

    assign flt_in_valid = unp_valid || flush_valid;
    assign flt_in_data  = unp_valid ? unp_data : '0;

    pd_interp_chain u_interp (
        .clk(clk),
        .rst(pipe_rst),
        .log2_factor(interp_log2),
        .in_valid(flt_in_valid),
        .in_ready(flt_in_ready),
        .in_data(flt_in_data),
        .out_valid(flt_out_valid),
        .out_ready(flt_out_ready),
        .out_data(flt_out_data)
    );

    // Prefetch FIFO: the DAC side cannot wait for the pipeline
    assign pre_n         = pre_w - pre_r;
    assign pre_valid     = pre_n != 0;
    assign flt_out_ready = !pre_n[PRE_AW];

    always_ff @(posedge clk) begin
        if (flt_out_valid && flt_out_ready) pre_mem[pre_w[PRE_AW-1:0]] <= flt_out_data;
        if (pipe_rst) begin
            pre_w <= '0;
            pre_r <= '0;
        end else begin
            pre_w <= pre_w + (PRE_AW + 1)'(flt_out_valid && flt_out_ready);
            pre_r <= pre_r + (PRE_AW + 1)'(pre_pop);
        end
    end

    // Response: both sources answer in the next clock, the source is the one at the request
    logic             req_q = 1'b0;
    logic             direct_q;
    logic [3:0][15:0] sample_q;

    assign upack_rd_en = dac_req && !direct;

    always_ff @(posedge clk) begin
        req_q         <= dac_req && !rst;
        direct_q      <= direct;
        sample_q      <= pre_pop ? pre_mem[pre_r[PRE_AW-1:0]] : '0;
        dac_rsp_valid <= req_q && !rst;
        dac_rsp_data  <= direct_q ? sample_q : (upack_rd_valid ? upack_rd_data : '0);
    end
endmodule
