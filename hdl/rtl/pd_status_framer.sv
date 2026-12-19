// SPDX-License-Identifier: BSD-2-Clause
// TX status datagram (contract section 4): one 64-byte UDP payload every 'period' clocks.
//
// Handshake with the arbiter: pending stays high until go; go in cycle t puts the first preamble
// byte on txd in t + 1 and the frame follows without gaps. The counters are sampled in the cycle
// of go, so they are as fresh as possible and belong to one moment.
//
// The first frame leaves a full period after run rises: by then the counters, which are reset by
// the same edge in other clock domains, have arrived here. While the line is busy the due frames
// merge into one, seq has no holes.
// Status frames go before RX data, so a period close to the frame length (118 bytes and the IFG)
// would starve the RX stream. cfg and period must be stable while run is high.
module pd_status_framer (
    input  logic        clk,
    input  logic        rst,
    input  logic        run,  // 0: reset; a frame that was granted is finished
    input  logic [31:0] period,
    input  pd_pkg::net_cfg_t      cfg,
    /* verilator lint_off UNUSEDSIGNAL */  // datagrams and bytes are not in the status
    input  pd_pkg::tx_in_stats_t  in_stats,
    /* verilator lint_on UNUSEDSIGNAL */
    input  pd_pkg::tx_out_stats_t out_stats,
    input  logic [31:0] capacity,
    output logic        pending,
    output logic        busy,  // a frame was granted or is on txd
    input  logic        go,
    output logic [7:0]  txd,
    output logic        tx_en
);
    localparam int PAY_LEN = pd_pkg::IQNET_STATUS_LEN;
    localparam int HDR_LEN = 49;  // preamble and SFD without the first byte, Ethernet, IPv4, UDP
    localparam int PRE_LEN = 7;
    localparam logic [15:0] UDP_LEN = 16'(8 + PAY_LEN);
    localparam logic [15:0] IP_LEN = 16'(20 + 8 + PAY_LEN);
    // Constant words of the IPv4 header: version, length, DF, TTL 64, UDP. No carry.
    localparam logic [15:0] IP_CONST_SUM = 16'h4500 + IP_LEN + 16'h4000 + 16'h4011;

    typedef enum logic [1:0] {IDLE, PREP, SEND, FCS} state_t;
    state_t state;

    logic accept;
    assign accept = go && pending;
    assign busy   = tx_en || accept;

    // Period timer, counts down to 1.
    logic [31:0] timer;
    logic        due;
    logic        start;
    assign start = state == IDLE && due && !pending && !tx_en;

    always_ff @(posedge clk) begin
        timer <= timer - 1'b1;
        if (start) begin
            due <= 1'b0;
        end
        if (timer[31:1] == '0) begin
            timer <= period;
            due   <= 1'b1;
        end
        if (rst || !run) begin
            timer <= period;
            due   <= 1'b0;
        end
    end

    // IPv4 header checksum, one 16-bit word per cycle with end-around carry.
    logic [31:0] seq;
    logic [2:0]  prep_n;
    logic [16:0] acc;
    logic [15:0] term;
    logic [15:0] ip_csum;

    always_comb begin
        case (prep_n)
            3'd0:    term = seq[15:0];
            3'd1:    term = cfg.local_ip[31:16];
            3'd2:    term = cfg.local_ip[15:0];
            3'd3:    term = cfg.host_ip[31:16];
            3'd4:    term = cfg.host_ip[15:0];
            default: term = 16'd0;  // the last carry
        endcase
    end
    assign ip_csum = ~acc[15:0];

    logic [HDR_LEN*8-1:0] hdr;  // first byte on the wire in the top bits
    logic [PAY_LEN*8-1:0] pay;  // first byte on the wire in the low bits
    assign hdr = {
        {6{8'h55}}, 8'hD5,
        cfg.host_mac, cfg.local_mac, 16'h0800,
        16'h4500, IP_LEN, seq[15:0], 16'h4000, 16'h4011, ip_csum, cfg.local_ip, cfg.host_ip,
        cfg.local_port, cfg.host_port, UDP_LEN, 16'h0000
    };
    assign pay = {
        out_stats.underflow_samples,
        31'd0, out_stats.running,
        capacity,
        in_stats.bad,
        in_stats.drops,
        in_stats.late,
        in_stats.gaps,
        out_stats.underflows,
        out_stats.fill,
        in_stats.received,
        out_stats.consumed,
        seq,
        pd_pkg::IQNET_STATUS_MAGIC
    };

    // The frame without its first byte, next byte in the low bits. The header is loaded while the
    // frame is prepared, the payload on go.
    logic [(HDR_LEN+PAY_LEN)*8-1:0] sr;
    logic [6:0]  byte_n;  // bytes of sr already sent
    logic [1:0]  fcs_n;
    logic [31:0] crc, crc_next;

    pd_crc32 u_crc (.crc_in(crc), .data(sr[7:0]), .crc_out(crc_next));

    always_ff @(posedge clk) begin
        case (state)
            IDLE: begin
                tx_en  <= 1'b0;
                prep_n <= '0;
                acc    <= {1'b0, IP_CONST_SUM};
                if (start) begin
                    state <= PREP;
                end
            end
            PREP: begin
                if (!pending) begin
                    prep_n <= prep_n + 1'b1;
                    acc    <= {1'b0, acc[15:0]} + {1'b0, term} + 17'(acc[16]);
                    if (prep_n == 3'd6) begin
                        pending <= 1'b1;
                        for (int i = 0; i < HDR_LEN; i++) begin
                            sr[8*i+:8] <= hdr[8*(HDR_LEN-1-i)+:8];
                        end
                    end
                end
                if (!run) begin
                    pending <= 1'b0;
                    state   <= IDLE;
                end
                if (accept) begin
                    sr[HDR_LEN*8+:PAY_LEN*8] <= pay;
                    pending <= 1'b0;
                    seq     <= seq + 1'b1;
                    txd     <= 8'h55;
                    tx_en   <= 1'b1;
                    byte_n  <= '0;
                    crc     <= '1;
                    state   <= SEND;
                end
            end
            SEND: begin
                txd    <= sr[7:0];
                sr     <= {8'd0, sr[$high(sr):8]};
                byte_n <= byte_n + 1'b1;
                fcs_n  <= '0;
                if (byte_n >= 7'(PRE_LEN)) begin
                    crc <= crc_next;
                end
                if (byte_n == 7'(HDR_LEN + PAY_LEN - 1)) begin
                    state <= FCS;
                end
            end
            default: begin
                txd   <= ~crc[8*fcs_n+:8];
                fcs_n <= fcs_n + 1'b1;
                if (fcs_n == 2'd3) begin
                    state <= IDLE;
                end
            end
        endcase
        if (!run) begin
            seq <= '0;
        end
        if (rst) begin
            state   <= IDLE;
            pending <= 1'b0;
            tx_en   <= 1'b0;
            seq     <= '0;
        end
    end
endmodule
