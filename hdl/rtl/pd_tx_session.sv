// SPDX-License-Identifier: BSD-2-Clause
// The whole TX path between the registers and the pins: pd_tx_ingress (grx) -> data and
// descriptor FIFOs -> pd_tx_frontend (smp), pd_status_framer (gtx), and the session control that
// starts and stops them.
//
// Ports, by clock domain:
//   axi   enable, link_up, snapshot and the configuration are registers of pd_regs; armed,
//         running, snapshot_done, in_stats and out_stats go back to it. start_level is in bytes,
//         status_period in gtx clocks.
//   (async) speed_mode of gmii_to_rgmii; every domain has its own synchroniser.
//   grx   phy_rx* from gmii_to_rgmii, gem_rx* to the GEM. The GEM path is always alive. The
//         domain has no reset: gmii_rx_clk comes from the PHY and may be absent.
//   smp   dac_req/dac_rsp_* to util_rfifo, upack_* to util_upack2.
//   gtx   st_* connect to the ports of the same names of pd_gmii_arb.
//
// Session control. One FSM in axi gives each of the other domains a level command (cmd_*) and
// the domain returns three levels: seen (the command as it arrived), act (not idle) and rdy
// (running). A command changes only after its previous value has been seen, so no transition is
// lost, however slow or stopped the clock is and however fast enable toggles.
//   OFF      all domains idle. enable = 1 copies the configuration into cfg_q -> START_S
//   START_S  smp: DAC to the direct path (zeros), FIFOs empty, player running -> START_G
//   START_G  grx: ingress running, matches frames of the stream -> START_T
//   START_T  gtx: status framer running, the reset counters have arrived there -> RUN (armed)
//   STOP     all commands withdrawn at once, so that a dead gmii_rx_clk cannot hold the DAC
// enable = 0 in any state leads to STOP and then OFF, where a new start waits until the writer
// (grx) is idle as well. cfg_q, and with it every configuration signal in the other domains, is
// therefore constant from before a domain starts until after all of them have stopped, whatever
// is written to the registers meanwhile.
//
// The FIFOs are never reset. smp pops both of them continuously while the player is stopped. At
// a start the writer has been idle since before cmd_s, and the player runs only after the last
// pointer has crossed and both FIFOs are empty: nothing of the previous session can be played.
//
// smp_rst or gtx_rst in the middle of a session loses the state of one side; the domain reports
// lost until its command is withdrawn and the session restarts from offset 0.
//
// armed: with enable = 1 all domains are running, which needs all four clocks but neither data
// nor link_up. With enable = 0 it stays high until the DAC is back on the DMA path and no status
// frame is on the wire; a stopped gmii_rx_clk does not delay it.
//
// Counters cross through free-running mailboxes. A snapshot waits for two updates of each:
// the first may have left its domain before the request, the second can not. With gmii_rx_clk or
// smp_clk stopped snapshot_done therefore stays 0, as in the RX part.
module pd_tx_session #(
    parameter int FIFO_AW       = 15,      // data FIFO, 2^FIFO_AW words of 8 bytes
    parameter int DESC_AW       = 10,
    parameter int GEM_DELAY     = 64,
    parameter int START_TIMEOUT = 1 << 19
) (
    input  logic        axi_clk,
    input  logic        axi_rst,
    input  logic        enable,
    input  logic        link_up,
    input  logic        snapshot,       // one-cycle pulse
    input  pd_pkg::net_cfg_t cfg,
    input  pd_pkg::fmt_t     format,
    input  logic        two_ch,
    input  logic        ch_sel,
    input  logic [1:0]  interp_log2,
    input  logic [31:0] start_level,
    input  logic [31:0] status_period,
    output logic        armed,
    output logic        running,        // the player is in RUN
    output logic        snapshot_done,
    output pd_pkg::tx_in_stats_t  in_stats,   // the last snapshot
    output pd_pkg::tx_out_stats_t out_stats,

    input  logic [1:0]  speed_mode,

    input  logic        grx_clk,
    input  logic [7:0]  phy_rxd,
    input  logic        phy_rx_dv,
    input  logic        phy_rx_er,
    output logic [7:0]  gem_rxd,
    output logic        gem_rx_dv,
    output logic        gem_rx_er,

    input  logic        smp_clk,
    input  logic        smp_rst,
    input  logic        dac_req,
    output logic        dac_rsp_valid,
    output logic [3:0][15:0] dac_rsp_data,
    output logic        upack_rd_en,
    input  logic        upack_rd_valid,
    input  logic [3:0][15:0] upack_rd_data,

    input  logic        gtx_clk,
    input  logic        gtx_rst,
    output logic        st_pending,
    output logic        st_allowed,
    input  logic        st_go,
    output logic [7:0]  st_txd,
    output logic        st_tx_en
);
    import pd_pkg::*;

    localparam logic [31:0] CAPACITY = 32'd8 << FIFO_AW;

    // Clocks between seeing a command and acting on it. Covers the Gray pointers of the last
    // writes and the configuration, which cross next to the command through equal synchronisers.
    localparam logic [2:0] SETTLE = 3'd7;

    typedef logic [FIFO_AW:0] level_t;

    typedef struct packed {
        net_cfg_t    net;
        fmt_t        format;
        logic        two_ch;
        logic        ch_sel;
        logic [1:0]  interp_log2;
        level_t      start_words;
        logic [31:0] status_period;
    } session_cfg_t;

    // ---------------------------------------------------------------- axi: session control

    typedef enum logic [2:0] {OFF, START_S, START_G, START_T, RUN, STOP} axi_state_t;
    axi_state_t   x_state = OFF;
    session_cfg_t cfg_q;
    logic cmd_s = 1'b0;
    logic cmd_g = 1'b0;
    logic cmd_t = 1'b0;

    // Levels of the other domains, all of them registers there
    logic s_seen, s_rdy, s_lost, s_direct;
    logic g_seen, g_rdy, g_act;
    logic t_seen, t_rdy, t_lost, t_act;
    logic s_seen_x, s_rdy_x, s_lost_x, s_act_x;
    logic g_seen_x, g_rdy_x, g_act_x;
    logic t_seen_x, t_rdy_x, t_lost_x, t_act_x;
    logic s_busy, g_busy, t_busy;
    logic lost;

    pd_sync u_sync_s_seen (.clk(axi_clk), .d(s_seen), .q(s_seen_x));
    pd_sync u_sync_s_rdy  (.clk(axi_clk), .d(s_rdy), .q(s_rdy_x));
    pd_sync u_sync_s_lost (.clk(axi_clk), .d(s_lost), .q(s_lost_x));
    pd_sync u_sync_s_act  (.clk(axi_clk), .d(s_direct), .q(s_act_x));
    pd_sync u_sync_g_seen (.clk(axi_clk), .d(g_seen), .q(g_seen_x));
    pd_sync u_sync_g_rdy  (.clk(axi_clk), .d(g_rdy), .q(g_rdy_x));
    pd_sync u_sync_g_act  (.clk(axi_clk), .d(g_act), .q(g_act_x));
    pd_sync u_sync_t_seen (.clk(axi_clk), .d(t_seen), .q(t_seen_x));
    pd_sync u_sync_t_rdy  (.clk(axi_clk), .d(t_rdy), .q(t_rdy_x));
    pd_sync u_sync_t_lost (.clk(axi_clk), .d(t_lost), .q(t_lost_x));
    pd_sync u_sync_t_act  (.clk(axi_clk), .d(t_act), .q(t_act_x));

    assign s_busy = cmd_s || s_seen_x || s_act_x;
    assign g_busy = cmd_g || g_seen_x || g_act_x;
    assign t_busy = cmd_t || t_seen_x || t_act_x;
    assign lost   = s_lost_x || t_lost_x;
    assign armed  = enable ? x_state == RUN : s_busy || t_busy;

    // A level above the FIFO size would never be reached
    function automatic level_t to_words(logic [31:0] n);
        return n >= CAPACITY ? level_t'(CAPACITY >> 3) : level_t'((n + 32'd7) >> 3);
    endfunction

    always_ff @(posedge axi_clk) begin
        case (x_state)
            OFF: if (enable && !s_busy && !g_busy && !t_busy && !lost) begin
                cfg_q <= '{
                    net:           cfg,
                    format:        format,
                    two_ch:        two_ch,
                    ch_sel:        ch_sel,
                    interp_log2:   interp_log2,
                    start_words:   to_words(start_level),
                    status_period: status_period
                };
                cmd_s   <= 1'b1;
                x_state <= START_S;
            end
            START_S: if (s_rdy_x) begin
                cmd_g   <= 1'b1;
                x_state <= START_G;
            end
            START_G: if (g_rdy_x) begin
                cmd_t   <= 1'b1;
                x_state <= START_T;
            end
            START_T: if (t_rdy_x) begin
                x_state <= RUN;
            end
            RUN: ;
            default: begin  // STOP
                if (s_seen_x) cmd_s <= 1'b0;
                if (g_seen_x) cmd_g <= 1'b0;
                if (t_seen_x) cmd_t <= 1'b0;
                if (!cmd_s && !cmd_g && !cmd_t) x_state <= OFF;
            end
        endcase
        if (x_state != OFF && x_state != STOP && (!enable || lost)) begin
            // No new command in this cycle: STOP only withdraws those that were given
            cmd_g   <= cmd_g;
            cmd_t   <= cmd_t;
            x_state <= STOP;
        end
        if (axi_rst) begin
            cmd_s   <= 1'b0;
            cmd_g   <= 1'b0;
            cmd_t   <= 1'b0;
            x_state <= OFF;
        end
    end

    // ---------------------------------------------------------------- data path FIFOs

    logic       fifo_w_en;
    logic [63:0] fifo_w_data;
    level_t     fifo_w_level;
    logic       fifo_r_ready;
    logic       fifo_r_valid;
    logic [63:0] fifo_r_data;
    level_t     fifo_r_level;
    logic       desc_w_en;
    tx_desc_t   desc_w_data;
    logic [DESC_AW:0] desc_w_level;
    logic       desc_r_ready;
    logic       desc_r_valid;
    tx_desc_t   desc_r_data;
    logic [DESC_AW:0] desc_r_level;
    // The ingress checks the levels before it accepts a datagram
    logic       unused_fifo_full;
    logic       unused_desc_full;

    pd_afifo #(
        .WIDTH(64), .DEPTH(1 << FIFO_AW), .RAM_STYLE("block"), .RD_LAT(2)
    ) u_data_fifo (
        .w_clk(grx_clk),
        .w_en(fifo_w_en),
        .w_data(fifo_w_data),
        .w_full(unused_fifo_full),
        .w_level(fifo_w_level),
        .r_clk(smp_clk),
        .r_ready(fifo_r_ready),
        .r_valid(fifo_r_valid),
        .r_data(fifo_r_data),
        .r_level(fifo_r_level)
    );

    pd_afifo #(
        .WIDTH($bits(tx_desc_t)), .DEPTH(1 << DESC_AW), .RAM_STYLE("block"), .RD_LAT(2)
    ) u_desc_fifo (
        .w_clk(grx_clk),
        .w_en(desc_w_en),
        .w_data(desc_w_data),
        .w_full(unused_desc_full),
        .w_level(desc_w_level),
        .r_clk(smp_clk),
        .r_ready(desc_r_ready),
        .r_valid(desc_r_valid),
        .r_data(desc_r_data),
        .r_level(desc_r_level)
    );

    // ---------------------------------------------------------------- grx: ingress

    typedef enum logic [1:0] {G_IDLE, G_START, G_RUN, G_STOP} grx_state_t;
    grx_state_t g_state = G_IDLE;
    logic [2:0] g_cnt = '0;
    logic       g_run = 1'b0;
    logic       g_rdy_q = 1'b0;
    logic       g_act_q = 1'b0;
    logic       g_idle;
    logic       enable_g;
    logic [1:0] speed_g;
    logic       g_match;
    net_cfg_t   net_g;
    tx_in_stats_t g_stats;

    pd_sync u_sync_cmd_g (.clk(grx_clk), .d(cmd_g), .q(g_seen));
    pd_sync u_sync_enable_g (.clk(grx_clk), .d(enable), .q(enable_g));
    pd_sync #(.WIDTH(2)) u_sync_speed_g (.clk(grx_clk), .d(speed_mode), .q(speed_g));
    pd_sync #(.WIDTH($bits(net_cfg_t))) u_sync_net_g (.clk(grx_clk), .d(cfg_q.net), .q(net_g));

    assign g_rdy = g_rdy_q;
    assign g_act = g_act_q;
    // enable_g: after a stopped clock the command may be older than the register
    assign g_match = g_run && enable_g && speed_g == SPEED_1G;

    always_ff @(posedge grx_clk) begin
        g_cnt <= g_cnt + 1'b1;
        case (g_state)
            G_IDLE: begin
                g_cnt <= '0;
                if (g_seen) begin
                    g_act_q <= 1'b1;
                    g_state <= G_START;
                end
            end
            G_START: begin
                // run first, then the same time again for the counters to be zero
                if (g_cnt == SETTLE) begin
                    g_run   <= 1'b1;
                    g_rdy_q <= g_run;
                    if (g_run) g_state <= G_RUN;
                end
            end
            G_RUN: ;
            default: begin  // G_STOP
                if (g_cnt != SETTLE) begin
                    // idle may need a few clocks to fall after run
                end else if (!g_idle) begin
                    g_cnt <= SETTLE;
                end else begin
                    g_act_q <= 1'b0;
                    g_state <= G_IDLE;
                end
            end
        endcase
        if ((g_state == G_START || g_state == G_RUN) && !g_seen) begin
            g_run   <= 1'b0;
            g_rdy_q <= 1'b0;
            g_cnt   <= '0;
            g_state <= G_STOP;
        end
    end

    pd_tx_ingress #(
        .GEM_DELAY(GEM_DELAY), .FIFO_AW(FIFO_AW), .DESC_AW(DESC_AW)
    ) u_ingress (
        .clk(grx_clk),
        .phy_rxd(phy_rxd),
        .phy_rx_dv(phy_rx_dv),
        .phy_rx_er(phy_rx_er),
        .gem_rxd(gem_rxd),
        .gem_rx_dv(gem_rx_dv),
        .gem_rx_er(gem_rx_er),
        .run(g_run),
        .match_en(g_match),
        .cfg(net_g),
        .idle(g_idle),
        .fifo_w_en(fifo_w_en),
        .fifo_w_data(fifo_w_data),
        .fifo_w_level(fifo_w_level),
        .desc_w_en(desc_w_en),
        .desc_w_data(desc_w_data),
        .desc_w_level(desc_w_level),
        .stats(g_stats)
    );

    // ---------------------------------------------------------------- smp: player

    typedef enum logic [2:0] {S_LOST, S_IDLE, S_DRAIN, S_START, S_RUN} smp_state_t;
    smp_state_t s_state = S_LOST;
    logic [2:0] s_cnt = '0;
    logic       s_run = 1'b0;
    logic       s_rdy_q = 1'b0;
    logic       s_lost_q = 1'b0;
    logic       s_direct_q = 1'b0;
    logic       enable_s;
    logic       fe_fifo_ready;
    logic       fe_desc_ready;
    logic [1:0] format_s;
    logic       two_ch_s;
    logic       ch_sel_s;
    logic [1:0] interp_s;
    level_t     start_words_s;
    tx_out_stats_t s_stats;

    pd_sync u_sync_cmd_s (.clk(smp_clk), .d(cmd_s), .q(s_seen));
    pd_sync u_sync_enable_s (.clk(smp_clk), .d(enable), .q(enable_s));
    pd_sync #(.WIDTH(6 + FIFO_AW + 1)) u_sync_cfg_s (
        .clk(smp_clk),
        .d({cfg_q.format, cfg_q.two_ch, cfg_q.ch_sel, cfg_q.interp_log2, cfg_q.start_words}),
        .q({format_s, two_ch_s, ch_sel_s, interp_s, start_words_s})
    );

    assign s_rdy    = s_rdy_q;
    assign s_lost   = s_lost_q;
    assign s_direct = s_direct_q;

    assign fifo_r_ready = s_run ? fe_fifo_ready : 1'b1;
    assign desc_r_ready = s_run ? fe_desc_ready : 1'b1;

    always_ff @(posedge smp_clk) begin
        s_cnt <= s_cnt + 1'b1;
        case (s_state)
            S_LOST: begin
                s_lost_q <= s_seen;
                if (!s_seen) s_state <= S_IDLE;
            end
            S_IDLE: begin
                s_cnt <= '0;
                if (s_seen) begin
                    s_direct_q <= 1'b1;
                    s_state    <= S_DRAIN;
                end
            end
            S_DRAIN: begin
                // The levels count the words inside the read pipeline, r_valid does not
                if (s_cnt == SETTLE) begin
                    s_cnt <= SETTLE;
                    if (fifo_r_level == 0 && desc_r_level == 0) begin
                        s_cnt   <= '0;
                        s_run   <= 1'b1;
                        s_state <= S_START;
                    end
                end
            end
            S_START: begin
                if (s_cnt == SETTLE) begin
                    s_rdy_q <= 1'b1;
                    s_state <= S_RUN;
                end
            end
            default: ;  // S_RUN
        endcase
        if ((s_state == S_DRAIN || s_state == S_START || s_state == S_RUN) && !s_seen) begin
            s_run      <= 1'b0;
            s_rdy_q    <= 1'b0;
            s_direct_q <= 1'b0;
            s_state    <= S_IDLE;
        end
        if (smp_rst) begin
            s_run      <= 1'b0;
            s_rdy_q    <= 1'b0;
            s_direct_q <= 1'b0;
            s_lost_q   <= 1'b1;
            s_state    <= S_LOST;
        end
    end

    pd_tx_frontend #(
        .FIFO_AW(FIFO_AW), .START_TIMEOUT(START_TIMEOUT)
    ) u_frontend (
        .clk(smp_clk),
        .rst(smp_rst),
        .direct(s_direct_q && enable_s),
        .run(s_run),
        .format(fmt_t'(format_s)),
        .two_ch(two_ch_s),
        .ch_sel(ch_sel_s),
        .interp_log2(interp_s),
        .start_level(start_words_s),
        .fifo_valid(fifo_r_valid && s_run),
        .fifo_data(fifo_r_data),
        .fifo_ready(fe_fifo_ready),
        .fifo_level(fifo_r_level),
        .desc_valid(desc_r_valid && s_run),
        .desc_data(desc_r_data),
        .desc_ready(fe_desc_ready),
        .dac_req(dac_req),
        .dac_rsp_valid(dac_rsp_valid),
        .dac_rsp_data(dac_rsp_data),
        .upack_rd_en(upack_rd_en),
        .upack_rd_valid(upack_rd_valid),
        .upack_rd_data(upack_rd_data),
        .stats(s_stats)
    );

    // ---------------------------------------------------------------- gtx: status frames

    typedef enum logic [2:0] {T_LOST, T_IDLE, T_START, T_RUN, T_REVOKE, T_FINISH} gtx_state_t;
    gtx_state_t t_state = T_LOST;
    logic [2:0] t_cnt = '0;
    logic [1:0] t_in_n = '0;   // mailbox updates still to wait for
    logic [1:0] t_out_n = '0;
    logic       t_run = 1'b0;
    logic       t_grant = 1'b0;
    logic       t_lost_q = 1'b0;
    logic       t_act_q = 1'b0;
    logic       t_busy_frame;
    logic       link_up_t;
    logic [1:0] speed_t;
    net_cfg_t   net_t;
    logic [31:0] period_t;
    tx_in_stats_t  in_stats_t;
    tx_out_stats_t out_stats_t;
    logic       in_update_t;
    logic       out_update_t;

    pd_sync u_sync_cmd_t (.clk(gtx_clk), .d(cmd_t), .q(t_seen));
    pd_sync u_sync_link_t (.clk(gtx_clk), .d(link_up), .q(link_up_t));
    pd_sync #(.WIDTH(2)) u_sync_speed_t (.clk(gtx_clk), .d(speed_mode), .q(speed_t));
    pd_sync #(.WIDTH($bits(net_cfg_t) + 32)) u_sync_cfg_t (
        .clk(gtx_clk), .d({cfg_q.net, cfg_q.status_period}), .q({net_t, period_t}));

    pd_bus_cdc #(.WIDTH($bits(tx_in_stats_t))) u_in_stats_t (
        .src_clk(grx_clk), .src_data(g_stats), .dst_clk(gtx_clk), .dst_data(in_stats_t),
        .dst_update(in_update_t));
    pd_bus_cdc #(.WIDTH($bits(tx_out_stats_t))) u_out_stats_t (
        .src_clk(smp_clk), .src_data(s_stats), .dst_clk(gtx_clk), .dst_data(out_stats_t),
        .dst_update(out_update_t));

    assign t_rdy      = t_grant;
    assign t_lost     = t_lost_q;
    assign t_act      = t_act_q;
    assign st_allowed = t_grant && link_up_t && speed_t == SPEED_1G;

    always_ff @(posedge gtx_clk) begin
        t_cnt <= t_cnt + 1'b1;
        if (in_update_t && t_in_n != 0) t_in_n <= t_in_n - 1'b1;
        if (out_update_t && t_out_n != 0) t_out_n <= t_out_n - 1'b1;
        case (t_state)
            T_LOST: begin
                t_lost_q <= t_seen;
                if (!t_seen) t_state <= T_IDLE;
            end
            T_IDLE: begin
                t_cnt   <= '0;
                t_in_n  <= 2'd2;
                t_out_n <= 2'd2;
                if (t_seen) begin
                    t_act_q <= 1'b1;
                    t_state <= T_START;
                end
            end
            T_START: begin
                if (t_cnt == SETTLE) begin
                    t_cnt <= SETTLE;
                    if (t_in_n == 0 && t_out_n == 0) begin
                        t_run   <= 1'b1;
                        t_grant <= 1'b1;
                        t_state <= T_RUN;
                    end
                end
            end
            T_RUN: ;
            T_REVOKE: begin
                // The arbiter may have granted a frame just before st_allowed fell; run must not
                // fall between its go and the first byte
                if (t_cnt == SETTLE) begin
                    t_run   <= 1'b0;
                    t_cnt   <= '0;
                    t_state <= T_FINISH;
                end
            end
            default: begin  // T_FINISH: the frame on the wire still uses the configuration
                if (t_cnt == SETTLE) begin
                    t_cnt <= SETTLE;
                    if (!t_busy_frame && !st_tx_en) begin
                        t_act_q <= 1'b0;
                        t_state <= T_IDLE;
                    end
                end
            end
        endcase
        if ((t_state == T_START || t_state == T_RUN) && !t_seen) begin
            t_run   <= t_run;
            t_grant <= 1'b0;
            t_cnt   <= '0;
            t_state <= T_REVOKE;
        end
        if (gtx_rst) begin
            t_run    <= 1'b0;
            t_grant  <= 1'b0;
            t_act_q  <= 1'b0;
            t_lost_q <= 1'b1;
            t_state  <= T_LOST;
        end
    end

    pd_status_framer u_status (
        .clk(gtx_clk),
        .rst(gtx_rst),
        .run(t_run),
        .period(period_t),
        .cfg(net_t),
        .in_stats(in_stats_t),
        .out_stats(out_stats_t),
        .capacity(CAPACITY),
        .pending(st_pending),
        .busy(t_busy_frame),
        .go(st_go),
        .txd(st_txd),
        .tx_en(st_tx_en)
    );

    // ---------------------------------------------------------------- axi: counters

    tx_in_stats_t  in_stats_x;
    tx_out_stats_t out_stats_x;
    logic       in_update_x;
    logic       out_update_x;
    logic [1:0] snap_in_n = '0;
    logic [1:0] snap_out_n = '0;
    logic       snap_busy = 1'b0;
    logic       snap_done = 1'b0;

    pd_bus_cdc #(.WIDTH($bits(tx_in_stats_t))) u_in_stats_x (
        .src_clk(grx_clk), .src_data(g_stats), .dst_clk(axi_clk), .dst_data(in_stats_x),
        .dst_update(in_update_x));
    pd_bus_cdc #(.WIDTH($bits(tx_out_stats_t))) u_out_stats_x (
        .src_clk(smp_clk), .src_data(s_stats), .dst_clk(axi_clk), .dst_data(out_stats_x),
        .dst_update(out_update_x));

    assign running       = armed && out_stats_x.running;
    assign snapshot_done = snap_done;

    always_ff @(posedge axi_clk) begin
        if (snapshot) begin
            snap_in_n  <= 2'd2;
            snap_out_n <= 2'd2;
            snap_busy  <= 1'b1;
            snap_done  <= 1'b0;
        end else begin
            if (in_update_x && snap_in_n != 0) snap_in_n <= snap_in_n - 1'b1;
            if (out_update_x && snap_out_n != 0) snap_out_n <= snap_out_n - 1'b1;
            if (snap_busy && snap_in_n == 0 && snap_out_n == 0) begin
                in_stats  <= in_stats_x;
                out_stats <= out_stats_x;
                snap_busy <= 1'b0;
                snap_done <= 1'b1;
            end
        end
        if (axi_rst) begin
            in_stats  <= '0;
            out_stats <= '0;
            snap_busy <= 1'b0;
            snap_done <= 1'b0;
        end
    end
endmodule
