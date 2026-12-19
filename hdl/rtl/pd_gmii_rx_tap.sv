// SPDX-License-Identifier: BSD-2-Clause
// Sits between the PHY and the GEM: every cycle reaches the GEM GEM_DELAY clocks later, except
// the frames of the TX stream, which are blanked from the first preamble byte to the last FCS
// byte. The delay gives the header match time to finish before the frame comes out.
//
// The bytes after the SFD of every frame are also handed to the ingress. match pulses together
// with the byte after the destination port (or with the end of the frame if there is none).
module pd_gmii_rx_tap #(
    parameter int GEM_DELAY = 64
) (
    input  logic       clk,
    input  logic [7:0] phy_rxd,
    input  logic       phy_rx_dv,
    input  logic       phy_rx_er,
    output logic [7:0] gem_rxd,
    output logic       gem_rx_dv,
    output logic       gem_rx_er,

    input  logic             match_en,
    /* verilator lint_off UNUSEDSIGNAL */  // host_mac: behind a router the source MAC differs
    input  pd_pkg::net_cfg_t cfg,
    /* verilator lint_on UNUSEDSIGNAL */

    output logic       byte_valid,
    output logic [7:0] byte_data,
    output logic       byte_err,   // rx_er with this byte or in the preamble
    output logic [5:0] byte_pos,   // 0 = first byte of the destination MAC, stays at 63
    output logic       match
);
    localparam logic [5:0] POS_LAST = 6'd37;  // low byte of the UDP destination port
    localparam int PRE_MAX = 15;              // bytes before the SFD; longer ones never match
    // Frame start to `match`: 38 header bytes, the SFD and four pipeline registers
    localparam int MATCH_LAT = 43;
    localparam int CW = $clog2(GEM_DELAY);

    initial begin
        if (GEM_DELAY < MATCH_LAT + PRE_MAX + 1) $fatal(1, "pd_gmii_rx_tap: GEM_DELAY too small");
    end

    // a: registered input, SFD search
    logic [7:0] a_d = '0;
    logic       a_dv = 1'b0;
    logic       a_er = 1'b0;
    logic       hunt = 1'b1;
    logic       body = 1'b0;
    logic       pre_err = 1'b0;
    logic [3:0] pre_n = '0;  // bytes before the SFD
    logic [5:0] pos = '0;

    always_ff @(posedge clk) begin
        a_d  <= phy_rxd;
        a_dv <= phy_rx_dv;
        a_er <= phy_rx_er;
        if (!a_dv) begin
            hunt    <= 1'b1;
            body    <= 1'b0;
            pre_err <= 1'b0;
            pre_n   <= '0;
            pos     <= '0;
        end else if (hunt) begin
            pre_err <= pre_err || a_er;
            if (a_d == 8'hd5) begin
                hunt <= 1'b0;
                body <= 1'b1;
            end else if (pre_n == 4'(PRE_MAX)) begin
                hunt <= 1'b0;
            end else begin
                pre_n <= pre_n + 1'b1;
            end
        end else if (pos != '1) begin
            pos <= pos + 1'b1;
        end
    end

    // Expected header byte and the bits of it that matter
    logic [7:0] want, mask;
    logic [5:0] b_pos = '0;

    always_comb begin
        case (b_pos)
            6'd0:    {mask, want} = {8'hff, cfg.local_mac[47:40]};
            6'd1:    {mask, want} = {8'hff, cfg.local_mac[39:32]};
            6'd2:    {mask, want} = {8'hff, cfg.local_mac[31:24]};
            6'd3:    {mask, want} = {8'hff, cfg.local_mac[23:16]};
            6'd4:    {mask, want} = {8'hff, cfg.local_mac[15:8]};
            6'd5:    {mask, want} = {8'hff, cfg.local_mac[7:0]};
            6'd12:   {mask, want} = {8'hff, 8'h08};  // IPv4
            6'd13:   {mask, want} = {8'hff, 8'h00};
            6'd14:   {mask, want} = {8'hff, 8'h45};  // no IP options
            6'd20:   {mask, want} = {8'h3f, 8'h00};  // not a fragment; DF may be anything
            6'd21:   {mask, want} = {8'hff, 8'h00};
            6'd23:   {mask, want} = {8'hff, 8'h11};  // UDP
            6'd26:   {mask, want} = {8'hff, cfg.host_ip[31:24]};
            6'd27:   {mask, want} = {8'hff, cfg.host_ip[23:16]};
            6'd28:   {mask, want} = {8'hff, cfg.host_ip[15:8]};
            6'd29:   {mask, want} = {8'hff, cfg.host_ip[7:0]};
            6'd30:   {mask, want} = {8'hff, cfg.local_ip[31:24]};
            6'd31:   {mask, want} = {8'hff, cfg.local_ip[23:16]};
            6'd32:   {mask, want} = {8'hff, cfg.local_ip[15:8]};
            6'd33:   {mask, want} = {8'hff, cfg.local_ip[7:0]};
            6'd34:   {mask, want} = {8'hff, cfg.host_port[15:8]};
            6'd35:   {mask, want} = {8'hff, cfg.host_port[7:0]};
            6'd36:   {mask, want} = {8'hff, cfg.local_port[15:8]};
            6'd37:   {mask, want} = {8'hff, cfg.local_port[7:0]};
            default: {mask, want} = 16'h0000;
        endcase
    end

    // b: body bytes; c: expected byte looked up; d: compared. The preamble length travels with
    // the bytes, because the next frame may start before this one is decided.
    logic       b_valid = 1'b0, c_valid = 1'b0, d_valid = 1'b0;
    logic       b_err = 1'b0, c_err = 1'b0, d_err = 1'b0;
    logic [7:0] b_d = '0, c_d = '0, d_d = '0;
    logic [5:0] c_pos = '0, d_pos = '0;
    logic       c_first = 1'b0;
    logic [3:0] c_pre = '0, d_pre = '0;
    logic [7:0] c_want = '0, c_mask = '0;
    logic       d_hit = 1'b0;
    logic       match_en_q = 1'b0;
    logic       match_q = 1'b0;
    logic       decide;

    assign decide = d_valid && d_hit && d_pos == POS_LAST && match_en_q;

    always_ff @(posedge clk) begin
        b_valid <= a_dv && body;
        b_err   <= a_er || pre_err;
        b_d     <= a_d;
        b_pos   <= pos;

        c_valid <= b_valid;
        c_err   <= b_err;
        c_d     <= b_d;
        c_pos   <= b_pos;
        c_first <= b_pos == '0;
        c_want  <= want;
        c_mask  <= mask;
        if (b_valid && b_pos == '0) c_pre <= pre_n;

        d_valid <= c_valid;
        d_err   <= c_err;
        d_d     <= c_d;
        d_pos   <= c_pos;
        d_hit   <= (c_first || d_hit) && ((c_d ^ c_want) & c_mask) == '0;
        if (c_valid && c_first) d_pre <= c_pre;

        match_en_q <= match_en;
        match_q    <= decide;
    end

    assign byte_valid = d_valid;
    assign byte_data  = d_d;
    assign byte_err   = d_err;
    assign byte_pos   = d_pos;
    assign match      = match_q;

    // Delay line. The countdown hits 1 exactly when the matched frame's first cycle leaves the
    // shift register. One counter is enough: two matches are at least 40 clocks apart, and the
    // later one is always decided after the earlier frame has started to come out.
    localparam int SRL_N = GEM_DELAY - 2;  // the rest: input and output registers

    (* shreg_extract = "yes" *) logic [9:0] dly[SRL_N] = '{default: '0};
    logic [CW-1:0] countdown = '0;
    logic          blanking = 1'b0;
    logic          blank;
    logic [7:0]    o_d = '0;
    logic          o_dv = 1'b0;
    logic          o_er = 1'b0;

    assign blank = (countdown == CW'(1) || blanking) && dly[SRL_N-1][8];

    always_ff @(posedge clk) begin
        dly[0] <= {a_er, a_dv, a_d};
        for (int i = 1; i < SRL_N; i++) dly[i] <= dly[i-1];

        if (decide) countdown <= CW'(GEM_DELAY - MATCH_LAT) - CW'(d_pre);
        else if (countdown != '0) countdown <= countdown - 1'b1;

        blanking <= blank;
        o_d      <= blank ? 8'h00 : dly[SRL_N-1][7:0];
        o_dv     <= dly[SRL_N-1][8] && !blank;
        o_er     <= dly[SRL_N-1][9] && !blank;
    end

    assign gem_rxd   = o_d;
    assign gem_rx_dv = o_dv;
    assign gem_rx_er = o_er;
endmodule
