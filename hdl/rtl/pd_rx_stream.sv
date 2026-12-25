// SPDX-License-Identifier: BSD-2-Clause
// RX streamer: util_cpack2 words in, iqnet datagrams on GMII out. Registers and the GMII
// arbiter are outside.
//
// Neither FIFO is ever reset, because the two sides could leave the reset in different cycles.
// Every start empties them from the read side instead, with a four-phase handshake between the
// smp and gtx state machines:
//
//   smp: IDLE -> FLUSH (a_flush = 1) -> REL (a_flush = 0) -> RUN (chunker on)
//   gtx: OFF -> SETTLE -> DRAIN -> ACK (g_ack = 1) -> ON (framer on)
//
// The smp side writes to the FIFOs only in RUN and leaves IDLE only when the gtx side is OFF, so
// nothing can slip in behind the drain. The gtx side answers a_flush even if enable is already
// 0, so an aborted start always runs to its end and both sides return to IDLE/OFF. Each side
// restarts when it sees that the other one has stopped: an enable pulse may be visible to one of
// them only, for example while the other clock stands still.
//
// On enable 1->0 a frame that is on the wire or granted is finished; everything else that was
// accepted is thrown away. armed needs all clocks, but no data, no link and no particular speed.
module pd_rx_stream #(
    parameter int FIFO_DEPTH = 4096,
    parameter int DESC_DEPTH = 16
) (
    input  logic             axi_clk,
    input  logic             axi_rst,
    input  logic             enable,
    input  logic             link_up,
    input  logic             clear,          // one-cycle pulses
    input  logic             snapshot,
    input  pd_pkg::net_cfg_t cfg,            // static while enabled or armed
    input  logic [13:0]      payload_len,
    input  logic [1:0]       speed_mode,     // asynchronous
    output logic             armed,
    output logic             streaming,
    output logic             snapshot_done,
    output logic [63:0]      datagrams,      // counters as of the last snapshot
    output logic [63:0]      bytes,
    output logic [63:0]      overflows,
    output logic [63:0]      linux_frames,
    output logic [63:0]      linux_drops,
    output logic [31:0]      fifo_hwm,

    input  logic             smp_clk,
    input  logic             smp_rst,
    input  logic             s_valid,
    input  logic [63:0]      s_data,
    output logic             smp_gate,       // 1: the words belong to the streamer, not the DMA
    output logic             chunk_run,      // the first word of a datagram follows its rise

    input  logic             gtx_clk,
    input  logic             gtx_rst,
    output logic             pending,
    output logic             allowed,
    input  logic             go,
    output logic [7:0]       txd,
    output logic             tx_en,
    output logic             arb_clear,
    input  logic [63:0]      arb_linux_frames,
    input  logic [63:0]      arb_linux_drops
);
    localparam int AW = $clog2(FIFO_DEPTH);
    localparam int DAW = $clog2(DESC_DEPTH);

    // ---------------------------------------------------------------- clock domain crossings

    // Handshake levels, each one a register of its source domain
    logic a_flush, a_req, a_run, a_act;
    logic g_ack, g_on, g_live, g_act;

    logic en_a, link_a, g_ack_a, g_on_a, g_act_a, clear_a;
    logic en_g, a_flush_g, a_req_g, clear_g;
    logic a_run_x, a_act_x, g_live_x, g_act_x;
    logic [1:0] speed_a, speed_g, speed_x;
    logic [10:0] payload_words_a;
    logic [13:0] payload_len_g;
    pd_pkg::net_cfg_t cfg_g;

    pd_sync u_sync_en_a (.clk(smp_clk), .d(enable), .q(en_a));
    pd_sync u_sync_en_g (.clk(gtx_clk), .d(enable), .q(en_g));
    pd_sync u_sync_link_a (.clk(smp_clk), .d(link_up), .q(link_a));
    pd_sync #(.WIDTH(2)) u_sync_speed_a (.clk(smp_clk), .d(speed_mode), .q(speed_a));
    pd_sync #(.WIDTH(2)) u_sync_speed_g (.clk(gtx_clk), .d(speed_mode), .q(speed_g));
    pd_sync #(.WIDTH(2)) u_sync_speed_x (.clk(axi_clk), .d(speed_mode), .q(speed_x));

    pd_sync #(.WIDTH(11)) u_sync_len_a (
        .clk(smp_clk), .d(payload_len[13:3]), .q(payload_words_a));
    pd_sync #(.WIDTH(14)) u_sync_len_g (.clk(gtx_clk), .d(payload_len), .q(payload_len_g));
    pd_sync #(.WIDTH($bits(cfg))) u_sync_cfg_g (.clk(gtx_clk), .d(cfg), .q(cfg_g));

    pd_sync u_sync_flush_g (.clk(gtx_clk), .d(a_flush), .q(a_flush_g));
    pd_sync u_sync_req_g (.clk(gtx_clk), .d(a_req), .q(a_req_g));
    pd_sync u_sync_ack_a (.clk(smp_clk), .d(g_ack), .q(g_ack_a));
    pd_sync u_sync_on_a (.clk(smp_clk), .d(g_on), .q(g_on_a));
    pd_sync u_sync_act_a (.clk(smp_clk), .d(g_act), .q(g_act_a));

    pd_sync u_sync_run_x (.clk(axi_clk), .d(a_run), .q(a_run_x));
    pd_sync u_sync_aact_x (.clk(axi_clk), .d(a_act), .q(a_act_x));
    pd_sync u_sync_live_x (.clk(axi_clk), .d(g_live), .q(g_live_x));
    pd_sync u_sync_gact_x (.clk(axi_clk), .d(g_act), .q(g_act_x));

    pd_pulse_sync u_clear_a (
        .src_clk(axi_clk), .src_pulse(clear), .dst_clk(smp_clk), .dst_pulse(clear_a));
    pd_pulse_sync u_clear_g (
        .src_clk(axi_clk), .src_pulse(clear), .dst_clk(gtx_clk), .dst_pulse(clear_g));

    // ---------------------------------------------------------------- smp: control

    typedef enum logic [1:0] {A_IDLE, A_FLUSH, A_REL, A_RUN} a_state_t;
    a_state_t a_state;
    logic     a_running;
    logic     a_start;
    logic     g_ack_aq;

    assign smp_gate  = en_a;
    assign chunk_run = a_running && en_a;
    assign a_running = a_state == A_RUN;
    assign a_start   = a_state == A_REL && g_on_a;

    always_ff @(posedge smp_clk) begin
        g_ack_aq <= g_ack_a;
        case (a_state)
            A_IDLE: begin
                // Also without en_a: a gtx clock that missed the stop must find the request
                // waiting when it comes back
                a_req <= 1'b1;
                if (en_a && !g_act_a) begin
                    a_flush <= 1'b1;
                    a_state <= A_FLUSH;
                end
            end
            A_FLUSH: begin
                if (g_ack_a) begin
                    a_flush <= 1'b0;
                    a_req   <= 1'b0;
                    a_state <= A_REL;
                end
            end
            A_REL: begin
                // g_ack falls in the cycle in which g_on rises, but the synchronisers may show
                // them one cycle apart. Two cycles without both: gtx has been ON and is OFF.
                if (g_on_a) a_state <= A_RUN;
                else if (!g_ack_a && !g_ack_aq) a_state <= A_IDLE;
            end
            default: begin
                if (!en_a || !g_on_a) a_state <= A_IDLE;
            end
        endcase
        a_run <= a_running;
        a_act <= a_state != A_IDLE;
        if (smp_rst) begin
            a_state <= A_IDLE;
            a_flush <= 1'b0;
            a_req   <= 1'b0;
            a_run   <= 1'b0;
            a_act   <= 1'b0;
        end
    end

    // ---------------------------------------------------------------- smp: chunker, FIFOs

    logic             data_w_en, data_w_full;
    logic [63:0]      data_w_data;
    logic [AW:0]      data_w_level;
    logic             desc_push, desc_w_full;
    pd_pkg::rx_desc_t desc_w_data;
    logic [63:0]      ovf;
    logic [31:0]      hwm;

    logic             data_valid, data_ready, desc_valid, desc_ready;
    logic [63:0]      data_data;
    logic [AW:0]      data_r_level;
    logic [DAW:0]     desc_r_level;
    pd_pkg::rx_desc_t desc_data;

    pd_chunker #(
        .FIFO_DEPTH(FIFO_DEPTH)
    ) u_chunker (
        .clk           (smp_clk),
        .rst           (smp_rst),
        // en_a: a_running falls one clock later, and a payload that began in that clock would be
        // counted as lost
        .enable        (chunk_run),
        .allowed       (link_a && speed_a == pd_pkg::SPEED_1G),
        .clear         (clear_a),
        .payload_words (payload_words_a),
        .in_valid      (s_valid),
        .in_data       (s_data),
        .fifo_w_en     (data_w_en),
        .fifo_w_data   (data_w_data),
        .fifo_w_full   (data_w_full),
        .fifo_w_level  (data_w_level),
        .desc_w_en     (desc_push),
        .desc_w_data   (desc_w_data),
        .desc_w_full   (desc_w_full),
        .overflows     (ovf)
    );

    always_ff @(posedge smp_clk) begin
        if (a_running && 32'(data_w_level) > hwm) hwm <= 32'(data_w_level);
        if (a_start || clear_a || smp_rst) hwm <= '0;
    end

    pd_afifo #(
        .WIDTH(64),
        .DEPTH(FIFO_DEPTH)
    ) u_data_fifo (
        .w_clk   (smp_clk),
        .w_en    (data_w_en),
        .w_data  (data_w_data),
        .w_full  (data_w_full),
        .w_level (data_w_level),
        .r_clk   (gtx_clk),
        .r_ready (data_ready),
        .r_valid (data_valid),
        .r_data  (data_data),
        .r_level (data_r_level)
    );

    // Descriptors that are still in the chunker when the stream stops die there
    /* verilator lint_off PINCONNECTEMPTY */
    pd_afifo #(
        .WIDTH($bits(pd_pkg::rx_desc_t)),
        .DEPTH(DESC_DEPTH)
    ) u_desc_fifo (
        .w_clk   (smp_clk),
        .w_en    (desc_push && a_running),
        .w_data  (desc_w_data),
        .w_full  (desc_w_full),
        .w_level (),
        .r_clk   (gtx_clk),
        .r_ready (desc_ready),
        .r_valid (desc_valid),
        .r_data  (desc_data),
        .r_level (desc_r_level)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // ---------------------------------------------------------------- gtx: control

    typedef enum logic [2:0] {G_OFF, G_SETTLE, G_DRAIN, G_ACK, G_ON} g_state_t;
    g_state_t   g_state;
    logic [1:0] settle_n;
    logic       g_start;
    logic       g_drain;
    logic       g_run;
    logic       g_run_q;
    logic       g_stop;   // a stop was seen during a frame, enable may be back already
    logic       f_desc_ready, f_data_ready;

    assign g_start = g_state == G_OFF && a_flush_g;
    assign g_drain = g_state == G_DRAIN;
    assign allowed = g_on && !g_stop && en_g && !a_req_g && speed_g == pd_pkg::SPEED_1G;

    always_ff @(posedge gtx_clk) begin
        case (g_state)
            G_OFF: begin
                settle_n <= '0;
                if (a_flush_g) g_state <= G_SETTLE;
            end
            G_SETTLE: begin
                // The write pointers of the last words may arrive later than a_flush
                settle_n <= settle_n + 1'b1;
                if (settle_n == '1) g_state <= G_DRAIN;
            end
            G_DRAIN: begin
                // The level also counts words on their way from the RAM, r_valid does not
                if (data_r_level == '0 && desc_r_level == '0) begin
                    g_ack   <= 1'b1;
                    g_state <= G_ACK;
                end
            end
            G_ACK: begin
                if (!a_flush_g) begin
                    g_ack   <= 1'b0;
                    g_on    <= 1'b1;
                    g_stop  <= 1'b0;
                    g_state <= G_ON;
                end
            end
            default: begin
                if (!en_g || a_req_g) g_stop <= 1'b1;
                if ((g_stop || !en_g || a_req_g) && !tx_en && !go) begin
                    g_on    <= 1'b0;
                    g_state <= G_OFF;
                end
            end
        endcase
        g_act  <= g_state != G_OFF;
        g_live <= g_on && !g_stop;  // armed must not show a stream that is about to restart
        if (gtx_rst) begin
            g_state <= G_OFF;
            g_ack   <= 1'b0;
            g_on    <= 1'b0;
            g_live  <= 1'b0;
            g_act   <= 1'b0;
        end
    end

    // ---------------------------------------------------------------- gtx: framer

    logic [63:0] framer_datagrams, framer_bytes;
    logic        underrun;

    // The framer registers payload_len, so it gets the first descriptor one cycle later
    always_ff @(posedge gtx_clk) g_run_q <= g_on;
    assign g_run      = g_on && g_run_q;
    assign desc_ready = g_drain || (g_run && f_desc_ready);
    assign data_ready = g_drain || (g_run && f_data_ready);

    pd_framer u_framer (
        .clk         (gtx_clk),
        .rst         (!g_on),
        .cfg         (cfg_g),
        .payload_len (payload_len_g),
        .desc_valid  (desc_valid && g_run),
        .desc_data   (desc_data),
        .desc_ready  (f_desc_ready),
        .data_valid  (data_valid && g_run),
        .data_data   (data_data),
        .data_ready  (f_data_ready),
        .pending     (pending),
        .go          (go),
        .txd         (txd),
        .tx_en       (tx_en),
        .clear       (clear_g),
        .datagrams   (framer_datagrams),
        .bytes       (framer_bytes),
        .underrun    (underrun)
    );

    // A descriptor is written after its data, and the FIFO delivers a word in every cycle
    always_ff @(posedge gtx_clk) begin
        assert (!underrun || !g_on || gtx_rst) else $error("pd_rx_stream: payload underrun");
    end

    // Copies that survive the stop
    logic [63:0] hold_datagrams, hold_bytes, hold_lframes, hold_ldrops;

    assign arb_clear = g_start || clear_g;

    always_ff @(posedge gtx_clk) begin
        if (g_on) begin
            hold_datagrams <= framer_datagrams;
            hold_bytes     <= framer_bytes;
        end
        if (g_act) begin
            hold_lframes <= arb_linux_frames;
            hold_ldrops  <= arb_linux_drops;
        end
        if (arb_clear || gtx_rst) begin
            hold_datagrams <= '0;
            hold_bytes     <= '0;
            hold_lframes   <= '0;
            hold_ldrops    <= '0;
        end
    end

    // ---------------------------------------------------------------- snapshot

    // The counters of each domain travel in a mailbox together with the last request toggle that
    // the domain has seen. A value that carries the current toggle was sampled after the
    // request, so no separate acknowledge is needed. The toggle is delayed by two cycles so that
    // a clear issued together with the snapshot takes effect first.
    logic        snap_req = 1'b0;
    logic        snap_busy = 1'b0;
    logic        snap_req_a, snap_req_g;
    logic [1:0]  snap_a_q, snap_g_q;
    logic        snap_tag_a, snap_tag_g;
    logic [63:0] snap_ovf, snap_datagrams, snap_bytes, snap_lframes, snap_ldrops;
    logic [31:0] snap_hwm;

    pd_sync u_sync_snap_a (.clk(smp_clk), .d(snap_req), .q(snap_req_a));
    pd_sync u_sync_snap_g (.clk(gtx_clk), .d(snap_req), .q(snap_req_g));
    always_ff @(posedge smp_clk) snap_a_q <= {snap_a_q[0], snap_req_a};
    always_ff @(posedge gtx_clk) snap_g_q <= {snap_g_q[0], snap_req_g};

    /* verilator lint_off PINCONNECTEMPTY */
    pd_bus_cdc #(
        .WIDTH(1 + 64 + 32)
    ) u_snap_a (
        .src_clk    (smp_clk),
        .src_data   ({snap_a_q[1], ovf, hwm}),
        .dst_clk    (axi_clk),
        .dst_data   ({snap_tag_a, snap_ovf, snap_hwm}),
        .dst_update ()
    );
    pd_bus_cdc #(
        .WIDTH(1 + 4 * 64)
    ) u_snap_g (
        .src_clk    (gtx_clk),
        .src_data   ({snap_g_q[1], hold_datagrams, hold_bytes, hold_lframes, hold_ldrops}),
        .dst_clk    (axi_clk),
        .dst_data   ({snap_tag_g, snap_datagrams, snap_bytes, snap_lframes, snap_ldrops}),
        .dst_update ()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // A request while the previous one still waits (a clock is stopped) joins it: a second
    // toggle would match the stale tags at once. That also holds across axi_rst, which the other
    // domains do not see, so snap_req and snap_busy are not reset.
    always_ff @(posedge axi_clk) begin
        if (snapshot) begin
            snapshot_done <= 1'b0;
            snap_busy     <= 1'b1;
            if (!snap_busy) snap_req <= !snap_req;
        end else if (snap_busy && snap_tag_a == snap_req && snap_tag_g == snap_req) begin
            snapshot_done <= 1'b1;
            snap_busy     <= 1'b0;
            datagrams     <= snap_datagrams;
            bytes         <= snap_bytes;
            overflows     <= snap_ovf;
            linux_frames  <= snap_lframes;
            linux_drops   <= snap_ldrops;
            fifo_hwm      <= snap_hwm;
        end
        if (axi_rst) begin
            snapshot_done <= 1'b0;
            datagrams     <= '0;
            bytes         <= '0;
            overflows     <= '0;
            linux_frames  <= '0;
            linux_drops   <= '0;
            fifo_hwm      <= '0;
        end
    end

    // ---------------------------------------------------------------- axi: status

    always_ff @(posedge axi_clk) begin
        armed <= enable ? a_run_x && g_live_x : a_act_x || g_act_x;
        if (axi_rst) armed <= 1'b0;
    end
    assign streaming = armed && link_up && speed_x == pd_pkg::SPEED_1G;
endmodule
