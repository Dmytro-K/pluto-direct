// SPDX-License-Identifier: BSD-2-Clause
// Receives the TX stream: takes its frames off the PHY before the GEM sees them, checks them and
// writes the accepted payloads into the data FIFO, one descriptor per datagram.
//
// A frame is known to be good only after its FCS, so payloads are staged first: they are written
// with a speculative pointer and committed at the end of the frame. The copy to the data FIFO
// runs at one word per clock, 8 times the line rate, and never waits (a payload without room is
// dropped whole). The staging RAM therefore holds one payload being copied plus the little that
// arrives meanwhile (below 1300 of 2048 words), and the queue of staged datagrams a dozen
// entries at most; neither needs a full flag.
module pd_tx_ingress #(
    parameter int GEM_DELAY = 64,
    parameter int FIFO_AW   = 15,
    parameter int DESC_AW   = 10
) (
    input  logic       clk,
    input  logic [7:0] phy_rxd,
    input  logic       phy_rx_dv,
    input  logic       phy_rx_er,
    output logic [7:0] gem_rxd,
    output logic       gem_rx_dv,
    output logic       gem_rx_er,

    input  logic             run,       // the rising edge clears the state and the counters
    input  logic             match_en,  // run at 1G: take the stream's frames
    input  pd_pkg::net_cfg_t cfg,
    output logic             idle,      // run is low and nothing will be written any more

    output logic              fifo_w_en,
    output logic [63:0]       fifo_w_data,
    input  logic [FIFO_AW:0]  fifo_w_level,
    output logic              desc_w_en,  // after the datagram's last data word
    output pd_pkg::tx_desc_t  desc_w_data,
    input  logic [DESC_AW:0]  desc_w_level,
    output pd_pkg::tx_in_stats_t stats
);
    import pd_pkg::*;

    localparam int STAGE_AW = 11;  // 16 KiB
    localparam int QUEUE_AW = 5;
    // The UDP length covers 8 bytes of UDP header, 16 of stream header and the payload
    localparam logic [12:0] UDP_WORDS_MIN = 13'((8 + IQNET_HDR_LEN + IQNET_BURST) / 8);
    localparam logic [12:0] UDP_WORDS_MAX = 13'((8 + IQNET_HDR_LEN + IQNET_MAX_PAYLOAD) / 8);
    localparam logic [10:0] HDR_WORDS = 11'((8 + IQNET_HDR_LEN) / 8);
    localparam logic [31:0] CRC_RESIDUE = 32'hdebb_20e3;
    localparam int GAP_MAX_LOG2 = 21;  // 16 MiB in words; longer gaps are not played

    function automatic logic [31:0] crc_next(logic [31:0] crc, logic [7:0] d);
        logic [31:0] c;
        c = crc ^ {24'b0, d};
        for (int i = 0; i < 8; i++) c = c[0] ? (c >> 1) ^ 32'hedb8_8320 : c >> 1;
        return c;
    endfunction

    logic       t_valid, t_err, t_match;
    logic [7:0] t_data;
    logic [5:0] t_pos;

    pd_gmii_rx_tap #(.GEM_DELAY(GEM_DELAY)) u_tap (
        .clk(clk),
        .phy_rxd(phy_rxd), .phy_rx_dv(phy_rx_dv), .phy_rx_er(phy_rx_er),
        .gem_rxd(gem_rxd), .gem_rx_dv(gem_rx_dv), .gem_rx_er(gem_rx_er),
        .match_en(match_en), .cfg(cfg),
        .byte_valid(t_valid), .byte_data(t_data), .byte_err(t_err), .byte_pos(t_pos),
        .match(t_match)
    );

    logic run_q = 1'b0;
    logic start;
    assign start = run && !run_q;
    always_ff @(posedge clk) run_q <= run;

    // Last 8 bytes of the frame, the oldest in [7:0]: header fields and payload words are both
    // picked from here.
    logic [63:0] sh = '0;
    logic        p_valid = 1'b0;
    logic        p_first = 1'b0, p_ip_len = 1'b0, p_udp_len = 1'b0, p_magic = 1'b0, p_hdr = 1'b0;
    logic        p_word = 1'b0;  // sh holds a whole word counted from the first payload byte
    logic        in_payload = 1'b0;
    logic [2:0]  lane = '0;

    always_ff @(posedge clk) begin
        p_valid   <= t_valid;
        p_first   <= t_valid && t_pos == 6'd0;
        p_ip_len  <= t_valid && t_pos == 6'd17;
        p_udp_len <= t_valid && t_pos == 6'd39;
        p_magic   <= t_valid && t_pos == 6'd45;
        p_hdr     <= t_valid && t_pos == 6'd57;
        p_word    <= t_valid && in_payload && lane == 3'd7;
        if (t_valid) begin
            sh   <= {t_data, sh[63:8]};
            lane <= in_payload ? lane + 1'b1 : 3'd0;
            if (t_pos == 6'd57) in_payload <= 1'b1;
        end else begin
            in_payload <= 1'b0;
        end
    end

    // FCS and rx_er
    logic [31:0] crc = '1;
    logic        crc_ok = 1'b0;
    logic        err = 1'b0;

    always_ff @(posedge clk) begin
        crc    <= t_valid ? crc_next(crc, t_data) : '1;
        crc_ok <= crc == CRC_RESIDUE;
        if (t_valid) err <= t_err || (err && t_pos != 6'd0);
    end

    // Header checks. They settle within a few clocks of the UDP length, long before p_hdr.
    logic [15:0] ip_len = '0;
    logic [15:0] udp_len = '0;
    logic [15:0] ip_want = '0;
    logic [12:0] udp_words;
    logic        ip_ok = 1'b0;
    logic        udp_ok = 1'b0;
    logic        magic_ok = 1'b0;
    logic        off_ok = 1'b0;
    logic        eob = 1'b0;
    logic [44:0] off_words = '0;
    logic [10:0] pay_words = '0;

    assign udp_words = udp_len[15:3];

    always_ff @(posedge clk) begin
        if (p_ip_len) ip_len <= {sh[55:48], sh[63:56]};
        if (p_udp_len) udp_len <= {sh[55:48], sh[63:56]};
        if (p_magic) magic_ok <= sh[63:32] == IQNET_TX_MAGIC;
        if (p_hdr) begin
            off_ok    <= sh[2:0] == '0;
            off_words <= sh[47:3];
            eob       <= sh[48];
        end
        ip_want   <= udp_len + 16'd20;
        ip_ok     <= ip_len == ip_want;
        udp_ok    <= udp_len[2:0] == '0 && udp_words >= UDP_WORDS_MIN
                     && udp_words <= UDP_WORDS_MAX;
        pay_words <= udp_words[10:0] - HDR_WORDS;
    end

    // Staging: payload words of a matched frame go in speculatively
    (* ram_style = "block" *) logic [63:0] stage[1 << STAGE_AW];
    logic [STAGE_AW-1:0] wr_ptr = '0;
    logic [STAGE_AW-1:0] wr_commit = '0;
    logic                mine = 1'b0;      // the current frame belongs to the stream
    logic                filling = 1'b0;
    logic                complete = 1'b0;  // all payload words are in
    logic [10:0]         words_left = '0;
    logic [1:0]          word_mod3 = '0;   // 24 bytes are 3 words
    logic                mod3_ok = 1'b0;
    logic [2:0]          tail_n = '0;      // bytes after the payload, saturates at 4
    logic                end_q = 1'b0;
    logic                good_q = 1'b0;
    logic                bad_q = 1'b0;
    logic                frame_ok;
    logic                stage_we;

    assign stage_we = p_word && filling;
    // At least 4 bytes must follow the payload, or its tail is really the FCS
    assign frame_ok = crc_ok && !err && magic_ok && off_ok && complete && mod3_ok && tail_n[2];

    always_ff @(posedge clk) begin
        if (stage_we) stage[wr_ptr] <= sh;
    end

    always_ff @(posedge clk) begin
        if (t_match) mine <= 1'b1;
        if (p_first) complete <= 1'b0;
        if (p_hdr) begin
            filling    <= mine && ip_ok && udp_ok;
            words_left <= pay_words;
            word_mod3  <= '0;
            tail_n     <= '0;
        end else if (stage_we) begin
            wr_ptr     <= wr_ptr + 1'b1;
            words_left <= words_left - 1'b1;
            word_mod3  <= word_mod3 == 2'd2 ? 2'd0 : word_mod3 + 1'b1;
            mod3_ok    <= word_mod3 == 2'd2;
            if (words_left == 11'd1) begin
                filling  <= 1'b0;
                complete <= 1'b1;
            end
        end
        if (p_valid && complete && !tail_n[2]) tail_n <= tail_n + 1'b1;

        end_q  <= p_valid && !t_valid;
        good_q <= end_q && mine && frame_ok;
        bad_q  <= end_q && mine && !frame_ok;
        if (end_q) begin
            mine    <= 1'b0;
            filling <= 1'b0;
        end
        if (good_q) wr_commit <= wr_ptr;
        if (bad_q) wr_ptr <= wr_commit;

        if (start || !run_q) begin
            mine      <= 1'b0;
            filling   <= 1'b0;
            good_q    <= 1'b0;
            bad_q     <= 1'b0;
            wr_ptr    <= '0;
            wr_commit <= '0;
        end
    end

    // Staged datagrams
    typedef struct packed {
        logic        eob;
        logic [44:0] offset;
        logic [10:0] len;
    } staged_t;

    (* ram_style = "distributed" *) logic [$bits(staged_t)-1:0] queue[1 << QUEUE_AW];
    logic [QUEUE_AW-1:0] q_wr = '0;
    logic [QUEUE_AW-1:0] q_rd = '0;

    always_ff @(posedge clk) begin
        if (good_q) queue[q_wr] <= {eob, off_words, pay_words};
    end

    // Copier: place the datagram on the stream's time scale, then move it or skip it
    typedef enum logic [2:0] {C_IDLE, C_DIFF, C_FLAGS, C_DECIDE, C_COPY, C_FLUSH, C_DESC} copy_t;

    copy_t               state = C_IDLE;
    staged_t             cur = '0;
    logic [STAGE_AW-1:0] rd_ptr = '0;
    logic [10:0]         copy_left = '0;
    logic [45:0]         expected = '0;  // in words; one more bit than an offset can have
    logic [45:0]         end_off = '0;
    logic [46:0]         diff = '0;
    logic                is_late = 1'b0;
    logic                is_gap = 1'b0;
    logic [23:0]         gap_words = '0;
    logic [FIFO_AW:0]    room = '0;
    logic                data_fits = 1'b0;
    logic                desc_fits = 1'b0;
    logic [63:0]         stage_q = '0;
    logic                stage_q_valid = 1'b0;
    logic                idle_q = 1'b1;
    logic                fifo_w_en_q = 1'b0;
    logic [63:0]         fifo_w_data_q = '0;
    logic                desc_w_en_q = 1'b0;
    tx_desc_t            desc_w_data_q = '0;
    tx_in_stats_t        stats_q = '0;

    assign idle        = idle_q;
    assign fifo_w_en   = fifo_w_en_q;
    assign fifo_w_data = fifo_w_data_q;
    assign desc_w_en   = desc_w_en_q;
    assign desc_w_data = desc_w_data_q;
    assign stats       = stats_q;

    always_ff @(posedge clk) begin
        stage_q       <= stage[rd_ptr];
        fifo_w_data_q <= stage_q;
    end

    always_ff @(posedge clk) begin
        stage_q_valid <= state == C_COPY;
        fifo_w_en_q   <= stage_q_valid;
        desc_w_en_q   <= 1'b0;
        idle_q        <= !run_q && state == C_IDLE;
        // The last word of the previous datagram is in fifo_w_level when C_IDLE starts, so it
        // is in room when C_DIFF uses it
        room          <= (FIFO_AW + 1)'(1 << FIFO_AW) - fifo_w_level;

        if (good_q) q_wr <= q_wr + 1'b1;
        if (bad_q) stats_q.bad <= stats_q.bad + 1'b1;

        case (state)
            C_IDLE: begin
                cur <= staged_t'(queue[q_rd]);
                if (run_q && q_wr != q_rd) begin
                    q_rd  <= q_rd + 1'b1;
                    state <= C_DIFF;
                end
            end
            C_DIFF: begin
                diff      <= {2'b00, cur.offset} - {1'b0, expected};
                end_off   <= {1'b0, cur.offset} + 46'(cur.len);
                data_fits <= room >= (FIFO_AW + 1)'(cur.len);
                state     <= C_FLAGS;
            end
            C_FLAGS: begin
                is_late   <= diff[46];
                is_gap    <= diff != '0;
                gap_words <= diff[45:0] > 46'(1 << GAP_MAX_LOG2) ? '0 : diff[23:0];
                desc_fits <= !desc_w_level[DESC_AW];
                copy_left <= cur.len;
                state     <= C_DECIDE;
            end
            C_DECIDE: begin
                if (!run_q) begin
                    state <= C_IDLE;
                end else if (is_late || !data_fits || !desc_fits) begin
                    if (is_late) stats_q.late <= stats_q.late + 1'b1;
                    else stats_q.drops <= stats_q.drops + 1'b1;
                    rd_ptr <= rd_ptr + copy_left;
                    state  <= C_IDLE;
                end else begin
                    state <= C_COPY;
                end
            end
            // From here the datagram is finished even if run falls: the data FIFO never holds
            // words without a descriptor
            C_COPY: begin
                rd_ptr    <= rd_ptr + 1'b1;
                copy_left <= copy_left - 1'b1;
                if (copy_left == 11'd1) state <= C_FLUSH;
            end
            C_FLUSH: state <= C_DESC;
            C_DESC: begin
                desc_w_en_q   <= 1'b1;
                desc_w_data_q <= '{
                    eob: cur.eob, offset_words: cur.offset, gap_words: gap_words,
                    len_words: cur.len
                };
                expected          <= end_off;
                stats_q.datagrams <= stats_q.datagrams + 1'b1;
                stats_q.bytes     <= stats_q.bytes + 64'({cur.len, 3'b000});
                stats_q.received  <= 64'({end_off, 3'b000});
                if (is_gap) stats_q.gaps <= stats_q.gaps + 1'b1;
                state <= C_IDLE;
            end
            default: state <= C_IDLE;
        endcase

        if (start) begin
            state         <= C_IDLE;
            stage_q_valid <= 1'b0;
            fifo_w_en_q   <= 1'b0;
            q_wr          <= '0;
            q_rd          <= '0;
            rd_ptr        <= '0;
            expected      <= '0;
            stats_q       <= '0;
        end
    end
endmodule
