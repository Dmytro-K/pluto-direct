// SPDX-License-Identifier: BSD-2-Clause
// Turns one descriptor and its payload words into an iqnet/UDP/IPv4/Ethernet frame on GMII,
// from the preamble to the FCS (section 2 of docs/design.md).
//
// The IPv4 and UDP checksums of the next frame are computed while the current one is on the
// wire. pending rises when that frame is ready, the previous one is completely out and the
// first payload word is waiting, and stays high until go. go in cycle t puts the first preamble
// byte on txd in t + 1 and the frame follows without gaps. go without pending is ignored. The
// inter-frame gap is the arbiter's business.
//
// A payload word that is late (underrun) is a fault of the FIFO owner: the frame goes out with
// wrong bytes, but the word is still read and thrown away, so later frames stay aligned.
module pd_framer (
    input  logic             clk,
    input  logic             rst,
    input  pd_pkg::net_cfg_t cfg,          // static while there is a descriptor or a frame
    input  logic [13:0]      payload_len,  // static from 2 cycles before the first descriptor
    input  logic             desc_valid,
    input  pd_pkg::rx_desc_t desc_data,
    output logic             desc_ready,
    input  logic             data_valid,
    input  logic [63:0]      data_data,
    output logic             data_ready,
    output logic             pending,
    input  logic             go,
    output logic [7:0]       txd,
    output logic             tx_en,
    input  logic             clear,
    output logic [63:0]      datagrams,    // frames and payload bytes completely sent
    output logic [63:0]      bytes,
    output logic             underrun
);
    // Header bytes after the first preamble byte, and how many of them the FCS covers
    localparam int HDR_LEN = 65;
    localparam logic [6:0] HDR_CRC = 7'd58;

    // Steps of the checksum sequence: 18 terms, then the accumulators settle
    localparam logic [4:0] STEP_FOLD = 5'd19;
    localparam logic [4:0] STEP_DONE = 5'd20;

    function automatic logic [31:0] swap32(logic [31:0] v);
        return {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction

    // Constants of the static payload_len, registered to keep adders out of the data path
    logic [15:0] total_len;
    logic [15:0] udp_len;
    logic [10:0] words_n;

    always_ff @(posedge clk) begin
        total_len <= 16'(payload_len) + 16'd44;
        udp_len   <= 16'(payload_len) + 16'd24;
        words_n   <= payload_len[13:3];
    end

    // Next frame: descriptor and header checksums
    logic             p_valid;
    logic             p_busy;
    logic [4:0]       p_step;
    pd_pkg::rx_desc_t p_desc;
    logic [15:0]      p_ip_csum;
    logic [15:0]      p_udp_csum;
    logic [127:0]     iq_hdr;     // iqnet header in wire order
    logic [15:0]      ip_term, ip_term_q;
    logic [15:0]      udp_term, udp_term_q;
    logic [23:0]      ip_acc, udp_acc;
    logic [16:0]      ip_fold, udp_fold;
    logic [15:0]      ip_sum, udp_sum;
    logic             accept;

    assign iq_hdr = {swap32(pd_pkg::IQNET_MAGIC), swap32(p_desc.seq),
                     swap32(p_desc.offset[31:0]), swap32(p_desc.offset[63:32])};

    always_comb begin
        case (p_step)
            5'd0:    ip_term = 16'h4500;
            5'd1:    ip_term = total_len;
            5'd2:    ip_term = p_desc.seq[15:0];
            5'd3:    ip_term = 16'h4000;
            5'd4:    ip_term = 16'h4011;
            5'd5:    ip_term = cfg.local_ip[31:16];
            5'd6:    ip_term = cfg.local_ip[15:0];
            5'd7:    ip_term = cfg.host_ip[31:16];
            5'd8:    ip_term = cfg.host_ip[15:0];
            default: ip_term = '0;
        endcase
        case (p_step)
            5'd0:    udp_term = cfg.local_ip[31:16];
            5'd1:    udp_term = cfg.local_ip[15:0];
            5'd2:    udp_term = cfg.host_ip[31:16];
            5'd3:    udp_term = cfg.host_ip[15:0];
            5'd4:    udp_term = 16'h0011;
            5'd5:    udp_term = udp_len;
            5'd6:    udp_term = cfg.local_port;
            5'd7:    udp_term = cfg.host_port;
            5'd8:    udp_term = udp_len;
            5'd9:    udp_term = iq_hdr[127:112];
            5'd10:   udp_term = iq_hdr[111:96];
            5'd11:   udp_term = iq_hdr[95:80];
            5'd12:   udp_term = iq_hdr[79:64];
            5'd13:   udp_term = iq_hdr[63:48];
            5'd14:   udp_term = iq_hdr[47:32];
            5'd15:   udp_term = iq_hdr[31:16];
            5'd16:   udp_term = iq_hdr[15:0];
            5'd17:   udp_term = p_desc.csum;
            default: udp_term = '0;
        endcase
    end

    // A folded sum with bit 16 set is small, so the end-around carry cannot overflow again
    assign ip_sum  = ip_fold[15:0] + 16'(ip_fold[16]);
    assign udp_sum = udp_fold[15:0] + 16'(udp_fold[16]);

    assign desc_ready = !p_valid && !p_busy;

    always_ff @(posedge clk) begin
        if (desc_valid && desc_ready) begin
            p_desc     <= desc_data;
            p_busy     <= 1'b1;
            p_step     <= '0;
            ip_term_q  <= '0;
            udp_term_q <= '0;
            ip_acc     <= '0;
            udp_acc    <= '0;
        end
        if (p_busy) begin
            p_step     <= p_step + 1'b1;
            ip_term_q  <= ip_term;
            udp_term_q <= udp_term;
            ip_acc     <= ip_acc + 24'(ip_term_q);
            udp_acc    <= udp_acc + 24'(udp_term_q);
            if (p_step == STEP_FOLD) begin
                ip_fold  <= {1'b0, ip_acc[15:0]} + 17'(ip_acc[23:16]);
                udp_fold <= {1'b0, udp_acc[15:0]} + 17'(udp_acc[23:16]);
            end
            if (p_step == STEP_DONE) begin
                p_ip_csum  <= ~ip_sum;
                p_udp_csum <= udp_sum == 16'hffff ? 16'hffff : ~udp_sum;
                p_valid    <= 1'b1;
                p_busy     <= 1'b0;
            end
        end
        if (accept) p_valid <= 1'b0;
        if (rst) begin
            p_valid <= 1'b0;
            p_busy  <= 1'b0;
        end
    end

    // Frame on the wire
    typedef enum logic [1:0] {IDLE, HDR, PAY, FCS} state_t;
    state_t               state;
    logic                 idle;
    logic [8*HDR_LEN-1:0] hdr_sr;
    logic [6:0]           hdr_left;
    logic [10:0]          frame_words;
    logic [10:0]          ser_left;    // payload words still to serialise
    logic [10:0]          rd_left;     // payload words still to read from the FIFO
    logic [63:0]          word;
    logic                 word_valid;
    logic [55:0]          pay_sr;
    logic [2:0]           byte_n;
    logic [1:0]           fcs_n;
    logic [31:0]          crc;
    logic [31:0]          crc_next;
    logic [31:0]          fcs;
    logic [7:0]           cur;         // header or payload byte that enters txd

    assign idle   = state == IDLE;
    assign accept = go && pending;
    assign fcs    = ~crc;

    // The word buffer is refilled up to 8 cycles ahead. In IDLE this only discards what an
    // underrun left behind.
    assign data_ready = rd_left != '0 && (!word_valid || idle);

    always_comb begin
        if (state == HDR) cur = hdr_sr[8*HDR_LEN-1-:8];
        else if (byte_n == '0) cur = word[7:0];
        else cur = pay_sr[7:0];
    end

    pd_crc32 u_crc (.crc_in(crc), .data(cur), .crc_out(crc_next));

    always_ff @(posedge clk) begin
        underrun <= 1'b0;
        if (data_valid && data_ready) begin
            rd_left <= rd_left - 1'b1;
            if (!idle) begin
                word       <= data_data;
                word_valid <= 1'b1;
            end
        end

        case (state)
            IDLE: begin
                tx_en      <= 1'b0;
                word_valid <= 1'b0;
                byte_n     <= '0;
                fcs_n      <= '0;
                crc        <= '1;
                if (accept) begin
                    txd         <= 8'h55;
                    tx_en       <= 1'b1;
                    hdr_sr      <= {48'h5555_5555_5555, 8'hd5,
                                    cfg.host_mac, cfg.local_mac, 16'h0800,
                                    16'h4500, total_len, p_desc.seq[15:0], 16'h4000, 16'h4011,
                                    p_ip_csum, cfg.local_ip, cfg.host_ip,
                                    cfg.local_port, cfg.host_port, udp_len, p_udp_csum,
                                    iq_hdr};
                    hdr_left    <= 7'(HDR_LEN);
                    frame_words <= words_n;
                    ser_left    <= words_n;
                    rd_left     <= words_n;
                    state       <= HDR;
                end
            end
            HDR: begin
                txd      <= cur;
                hdr_sr   <= hdr_sr << 8;
                hdr_left <= hdr_left - 1'b1;
                if (hdr_left <= HDR_CRC) crc <= crc_next;
                if (hdr_left == 7'd1) state <= PAY;
            end
            PAY: begin
                txd    <= cur;
                crc    <= crc_next;
                byte_n <= byte_n + 1'b1;
                pay_sr <= byte_n == '0 ? word[63:8] : pay_sr >> 8;
                if (byte_n == '0) begin
                    if (word_valid) word_valid <= 1'b0;
                    else underrun <= 1'b1;
                end
                if (byte_n == '1) begin
                    ser_left <= ser_left - 1'b1;
                    if (ser_left == 11'd1) state <= FCS;
                end
            end
            default: begin
                txd   <= fcs[8*fcs_n+:8];
                fcs_n <= fcs_n + 1'b1;
                if (fcs_n == '1) state <= IDLE;
            end
        endcase

        // tx_en in IDLE means that the last FCS byte is on the wire right now
        if (accept) pending <= 1'b0;
        else if (idle && !tx_en && p_valid && data_valid && rd_left == '0) pending <= 1'b1;

        if (idle && tx_en) begin
            datagrams <= datagrams + 1'b1;
            bytes     <= bytes + 64'({frame_words, 3'b000});
        end
        if (clear || rst) begin
            datagrams <= '0;
            bytes     <= '0;
        end

        if (rst) begin
            state      <= IDLE;
            tx_en      <= 1'b0;
            pending    <= 1'b0;
            word_valid <= 1'b0;
            rd_left    <= '0;
            underrun   <= 1'b0;
        end
    end
endmodule
