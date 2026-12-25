// SPDX-License-Identifier: BSD-2-Clause
// RX sample path: decimation, then packing of each channel for util_cpack2.
//
// The enables of each {I, Q} pair select the format of the channel: both CS16, I only CS8,
// Q only CS12. A change of the enables or of the factor restarts the path: a CS12 stream then
// begins with a complete burst of samples taken after the change.
module pd_rx_frontend (
    input  logic             clk,
    input  logic             rst,
    input  logic [1:0]       decim_log2,
    input  logic [3:0]       in_enable,    // {Q1, I1, Q0, I0}
    input  logic             in_valid,
    input  logic [3:0][15:0] in_data,      // [0] = I0
    output logic [3:0]       pack_enable,
    output logic             pack_valid,
    output logic [3:0][15:0] pack_data,
    output logic             smp_valid,    // the samples before packing, 12 bits signed
    output logic [3:0][15:0] smp_data
);
    // util_cpack2 needs a few clocks after a change of its enables. Until then no sample is
    // taken; this also covers enable bits that arrive one after another.
    localparam int SETTLE = 8;

    logic [3:0]                enable;
    logic [1:0]                log2_factor;
    logic                      valid;
    logic [3:0][15:0]          data;
    logic                      flush, resync, settling;
    logic [$clog2(SETTLE)-1:0] settle;

    assign settling = settle != '0;

    always_ff @(posedge clk) begin
        if (rst) begin
            enable      <= '0;
            log2_factor <= '0;
            valid       <= 1'b0;
            flush       <= 1'b1;
            resync      <= 1'b0;
            settle      <= '1;
        end else begin
            enable      <= in_enable;
            log2_factor <= decim_log2;
            valid       <= in_valid;
            flush       <= in_enable != enable;
            resync      <= decim_log2 != log2_factor;
            if (in_enable != enable || decim_log2 != log2_factor) begin
                settle <= '1;
            end else if (settling) begin
                settle <= settle - $bits(settle)'(1);
            end
        end
        data <= in_data;
    end

    logic             dec_valid;
    logic [3:0][15:0] dec_data;

    pd_decim_chain u_decim (
        .clk        (clk),
        .rst        (rst || settling),
        .log2_factor(log2_factor),
        .in_valid   (valid && !settling),
        .in_data    (data),
        .out_valid  (dec_valid),
        .out_data   (dec_data)
    );

    // Cuts the path from the rounding of the decimator into the error feedback of CS8
    logic             iq_valid;
    logic [3:0][15:0] iq_data;

    always_ff @(posedge clk) begin
        iq_valid <= dec_valid && !settling && !rst;
        iq_data  <= dec_data;
    end

    assign smp_valid = iq_valid;
    assign smp_data  = iq_data;

    logic [1:0] ch_valid;

    for (genvar ch = 0; ch < 2; ch++) begin : gen_ch
        pd_iq_pack u_pack (
            .clk      (clk),
            .rst      (rst),
            .flush    (flush),
            .resync   (resync),
            .en_i     (enable[2*ch]),
            .en_q     (enable[2*ch+1]),
            .in_valid (iq_valid),
            .in_i     (iq_data[2*ch]),
            .in_q     (iq_data[2*ch+1]),
            .out_valid(ch_valid[ch]),
            .out_i    (pack_data[2*ch]),
            .out_q    (pack_data[2*ch+1])
        );

        // CS12 fills both words although only Q is enabled. The gap during the flush restarts
        // util_cpack2 even where its enables stay the same, between CS16 and CS12: a half filled
        // word of the previous format would shift the new one.
        assign pack_enable[2*ch]   = !flush && (enable[2*ch] || enable[2*ch+1]);
        assign pack_enable[2*ch+1] = !flush && enable[2*ch+1];
    end

    // The word that is on its way out at a change still has the previous format
    assign pack_valid = |ch_valid && !flush;
endmodule
