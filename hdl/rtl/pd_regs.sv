// SPDX-License-Identifier: BSD-2-Clause
// AXI4-Lite register file of the pluto_direct core: section 5 of docs/design.md
//
// Everything is in the clk (AXI) domain except speed_mode, which is asynchronous and synchronised
// here. How to connect:
//   rx_enable .. rx_payload_len       pd_rx_stream (enable, link_up, clear, snapshot, cfg, ...)
//   rx_armed .. rx_fifo_hwm           pd_rx_stream, its AXI side status and counters
//   rx_decim_log2                     pd_rx_frontend, through a pd_sync #(.WIDTH(2)) on smp_clk;
//                                     it is a register and changes only while rx_enable = 0
//   tx_*                              the ports of pd_tx_session with the same names without tx_
//
// snapshot and clear are one-cycle pulses; enable and link_up written together with them change
// in the same cycle as the pulse. Configuration written while its enable is set is ignored, but
// the write still completes with OKAY. Unmapped addresses read as zero.
module pd_regs #(
    parameter int RX_FIFO_DEPTH = 4096,    // 64-bit words, FIFO_DEPTH
    parameter int TX_FIFO_BYTES = 262144
) (
    input  logic        clk,
    input  logic        rst,

    input  logic [11:0] s_axi_awaddr,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    input  logic [11:0] s_axi_araddr,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    input  logic [1:0]  speed_mode,

    output logic        rx_enable,
    output logic        rx_link_up,
    output logic        rx_snapshot,
    output logic        rx_clear,
    output pd_pkg::net_cfg_t rx_cfg,  // host: DST_*, local: SRC_*
    output logic [13:0] rx_payload_len,
    output logic [1:0]  rx_decim_log2,
    output pd_pkg::fmt_t rx_codec,
    output logic [1:0]  rx_codec_ch,
    input  logic        rx_armed,
    input  logic        rx_streaming,
    input  logic        rx_snapshot_done,
    input  logic [63:0] rx_datagrams,
    input  logic [63:0] rx_bytes,
    input  logic [63:0] rx_overflows,
    input  logic [63:0] rx_linux_frames,
    input  logic [63:0] rx_linux_drops,
    input  logic [31:0] rx_fifo_hwm,

    output logic        tx_enable,
    output logic        tx_link_up,
    output logic        tx_snapshot,
    output pd_pkg::net_cfg_t tx_cfg,
    output pd_pkg::fmt_t     tx_format,
    output logic        tx_two_ch,
    output logic        tx_ch_sel,
    output logic [1:0]  tx_interp_log2,
    output logic [31:0] tx_start_level,    // bytes
    output logic [31:0] tx_status_period,  // gtx clocks
    input  logic        tx_armed,
    input  logic        tx_running,
    input  logic        tx_snapshot_done,
    input  pd_pkg::tx_in_stats_t  tx_in_stats,
    input  pd_pkg::tx_out_stats_t tx_out_stats
);
    localparam logic [31:0] ID_VALUE = 32'h4C50_5149;  // 'I' 'Q' 'P' 'L' in memory
    localparam logic [31:0] VERSION_VALUE = 32'h0001_0002;
    // TX, RX decimation, TX interpolation, two channels, ADLNS; factors up to 2^3
    localparam logic [31:0] CAPS_VALUE = 32'h0000_031F;

    // Word addresses, written as the byte offsets of the contract
    typedef enum logic [9:0] {
        R_ID               = 10'(12'h000 >> 2),
        R_VERSION          = 10'(12'h004 >> 2),
        R_CTRL             = 10'(12'h008 >> 2),
        R_STATUS           = 10'(12'h00C >> 2),
        R_DST_MAC_LO       = 10'(12'h010 >> 2),
        R_DST_MAC_HI       = 10'(12'h014 >> 2),
        R_SRC_MAC_LO       = 10'(12'h018 >> 2),
        R_SRC_MAC_HI       = 10'(12'h01C >> 2),
        R_SRC_IP           = 10'(12'h020 >> 2),
        R_DST_IP           = 10'(12'h024 >> 2),
        R_PORTS            = 10'(12'h028 >> 2),
        R_PAYLOAD_LEN      = 10'(12'h02C >> 2),
        R_DATAGRAMS_LO     = 10'(12'h040 >> 2),
        R_DATAGRAMS_HI     = 10'(12'h044 >> 2),
        R_BYTES_LO         = 10'(12'h048 >> 2),
        R_BYTES_HI         = 10'(12'h04C >> 2),
        R_OVERFLOWS_LO     = 10'(12'h050 >> 2),
        R_OVERFLOWS_HI     = 10'(12'h054 >> 2),
        R_LINUX_FRAMES_LO  = 10'(12'h058 >> 2),
        R_LINUX_FRAMES_HI  = 10'(12'h05C >> 2),
        R_LINUX_DROPS_LO   = 10'(12'h060 >> 2),
        R_LINUX_DROPS_HI   = 10'(12'h064 >> 2),
        R_FIFO_HWM         = 10'(12'h068 >> 2),
        R_FIFO_DEPTH       = 10'(12'h06C >> 2),
        R_CAPS             = 10'(12'h070 >> 2),
        R_RX_DECIM         = 10'(12'h074 >> 2),
        R_RX_CODEC         = 10'(12'h078 >> 2),
        R_TX_CTRL          = 10'(12'h100 >> 2),
        R_TX_STATUS        = 10'(12'h104 >> 2),
        R_TX_HOST_MAC_LO   = 10'(12'h108 >> 2),
        R_TX_HOST_MAC_HI   = 10'(12'h10C >> 2),
        R_TX_LOCAL_MAC_LO  = 10'(12'h110 >> 2),
        R_TX_LOCAL_MAC_HI  = 10'(12'h114 >> 2),
        R_TX_HOST_IP       = 10'(12'h118 >> 2),
        R_TX_LOCAL_IP      = 10'(12'h11C >> 2),
        R_TX_PORTS         = 10'(12'h120 >> 2),
        R_TX_FORMAT        = 10'(12'h124 >> 2),
        R_TX_INTERP        = 10'(12'h128 >> 2),
        R_TX_START_LEVEL   = 10'(12'h12C >> 2),
        R_TX_STATUS_PERIOD = 10'(12'h130 >> 2),
        R_TX_FIFO_BYTES    = 10'(12'h134 >> 2),
        R_TX_DATAGRAMS_LO  = 10'(12'h140 >> 2),
        R_TX_DATAGRAMS_HI  = 10'(12'h144 >> 2),
        R_TX_BYTES_LO      = 10'(12'h148 >> 2),
        R_TX_BYTES_HI      = 10'(12'h14C >> 2),
        R_TX_CONSUMED_LO   = 10'(12'h150 >> 2),
        R_TX_CONSUMED_HI   = 10'(12'h154 >> 2),
        R_TX_RECEIVED_LO   = 10'(12'h158 >> 2),
        R_TX_RECEIVED_HI   = 10'(12'h15C >> 2),
        R_TX_UNDERFLOWS    = 10'(12'h160 >> 2),
        R_TX_GAPS          = 10'(12'h164 >> 2),
        R_TX_LATE          = 10'(12'h168 >> 2),
        R_TX_DROPS         = 10'(12'h16C >> 2),
        R_TX_BAD           = 10'(12'h170 >> 2),
        R_TX_FILL          = 10'(12'h174 >> 2),
        R_TX_UF_SAMPLES_LO = 10'(12'h178 >> 2),
        R_TX_UF_SAMPLES_HI = 10'(12'h17C >> 2)
    } reg_t;

    logic        wr_en;
    logic [9:0]  wr_addr;
    logic [31:0] wr_data;
    logic [3:0]  wr_strb;
    logic [9:0]  rd_addr;
    logic [31:0] rd_data;

    pd_axil_slave #(.ADDR_WIDTH(12)) u_axil (
        .clk(clk),
        .rst(rst),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .wr_en(wr_en),
        .wr_addr(wr_addr),
        .wr_data(wr_data),
        .wr_strb(wr_strb),
        .rd_addr(rd_addr),
        .rd_data(rd_data)
    );

    logic [1:0] speed_x;
    logic       speed_1g;
    pd_sync #(.WIDTH(2)) u_sync_speed (.clk(clk), .d(speed_mode), .q(speed_x));
    assign speed_1g = speed_x == pd_pkg::SPEED_1G;

    function automatic logic [31:0] merge(logic [31:0] old, logic [31:0] data, logic [3:0] strb);
        logic [31:0] r;
        for (int i = 0; i < 4; i++) r[8*i+:8] = strb[i] ? data[8*i+:8] : old[8*i+:8];
        return r;
    endfunction

    // snapshot_done must read 0 right after the write response, whatever the latency of the
    // block that owns the flag, so it is also masked here for a few cycles.
    logic [3:0] rx_snap_mask;
    logic [3:0] tx_snap_mask;

    // The writable registers as they read back, for the read side and for byte strobes.
    function automatic logic [31:0] cfg_word(logic [9:0] addr);
        case (addr)
            R_CTRL:             cfg_word = {30'd0, rx_link_up, rx_enable};
            R_DST_MAC_LO:       cfg_word = rx_cfg.host_mac[31:0];
            R_DST_MAC_HI:       cfg_word = {16'd0, rx_cfg.host_mac[47:32]};
            R_SRC_MAC_LO:       cfg_word = rx_cfg.local_mac[31:0];
            R_SRC_MAC_HI:       cfg_word = {16'd0, rx_cfg.local_mac[47:32]};
            R_SRC_IP:           cfg_word = rx_cfg.local_ip;
            R_DST_IP:           cfg_word = rx_cfg.host_ip;
            R_PORTS:            cfg_word = {rx_cfg.local_port, rx_cfg.host_port};
            R_PAYLOAD_LEN:      cfg_word = {18'd0, rx_payload_len};
            R_RX_DECIM:         cfg_word = {30'd0, rx_decim_log2};
            R_RX_CODEC:         cfg_word = {26'd0, rx_codec_ch, 1'b0, rx_codec};
            R_TX_CTRL:          cfg_word = {30'd0, tx_link_up, tx_enable};
            R_TX_HOST_MAC_LO:   cfg_word = tx_cfg.host_mac[31:0];
            R_TX_HOST_MAC_HI:   cfg_word = {16'd0, tx_cfg.host_mac[47:32]};
            R_TX_LOCAL_MAC_LO:  cfg_word = tx_cfg.local_mac[31:0];
            R_TX_LOCAL_MAC_HI:  cfg_word = {16'd0, tx_cfg.local_mac[47:32]};
            R_TX_HOST_IP:       cfg_word = tx_cfg.host_ip;
            R_TX_LOCAL_IP:      cfg_word = tx_cfg.local_ip;
            R_TX_PORTS:         cfg_word = {tx_cfg.local_port, tx_cfg.host_port};
            R_TX_FORMAT:        cfg_word = {26'd0, tx_ch_sel, tx_two_ch, 1'b0, tx_format};
            R_TX_INTERP:        cfg_word = {30'd0, tx_interp_log2};
            R_TX_START_LEVEL:   cfg_word = tx_start_level;
            R_TX_STATUS_PERIOD: cfg_word = tx_status_period;
            default:            cfg_word = '0;
        endcase
    endfunction

    logic [31:0] new_word;
    always_comb new_word = merge(cfg_word(wr_addr), wr_data, wr_strb);

    // Write side
    always_ff @(posedge clk) begin
        rx_snapshot  <= 1'b0;
        rx_clear     <= 1'b0;
        tx_snapshot  <= 1'b0;
        rx_snap_mask <= {rx_snap_mask[2:0], 1'b0};
        tx_snap_mask <= {tx_snap_mask[2:0], 1'b0};

        if (wr_en) begin
            case (wr_addr)
                R_CTRL: begin
                    {rx_link_up, rx_enable} <= new_word[1:0];
                    rx_snapshot <= new_word[2];
                    rx_clear    <= new_word[3];
                    if (new_word[2]) rx_snap_mask <= '1;
                end
                R_TX_CTRL: begin
                    {tx_link_up, tx_enable} <= new_word[1:0];
                    tx_snapshot <= new_word[2];
                    if (new_word[2]) tx_snap_mask <= '1;
                end
                default: ;
            endcase
        end

        if (wr_en && !rx_enable) begin
            case (wr_addr)
                R_DST_MAC_LO:  rx_cfg.host_mac[31:0] <= new_word;
                R_DST_MAC_HI:  rx_cfg.host_mac[47:32] <= new_word[15:0];
                R_SRC_MAC_LO:  rx_cfg.local_mac[31:0] <= new_word;
                R_SRC_MAC_HI:  rx_cfg.local_mac[47:32] <= new_word[15:0];
                R_SRC_IP:      rx_cfg.local_ip <= new_word;
                R_DST_IP:      rx_cfg.host_ip <= new_word;
                R_PORTS:       {rx_cfg.local_port, rx_cfg.host_port} <= new_word;
                R_PAYLOAD_LEN: rx_payload_len <= new_word[13:0];
                R_RX_DECIM:    rx_decim_log2 <= new_word[1:0];
                R_RX_CODEC: begin
                    rx_codec    <= pd_pkg::fmt_t'(new_word[2:0]);
                    rx_codec_ch <= new_word[5:4];
                end
                default: ;
            endcase
        end

        if (wr_en && !tx_enable) begin
            case (wr_addr)
                R_TX_HOST_MAC_LO:   tx_cfg.host_mac[31:0] <= new_word;
                R_TX_HOST_MAC_HI:   tx_cfg.host_mac[47:32] <= new_word[15:0];
                R_TX_LOCAL_MAC_LO:  tx_cfg.local_mac[31:0] <= new_word;
                R_TX_LOCAL_MAC_HI:  tx_cfg.local_mac[47:32] <= new_word[15:0];
                R_TX_HOST_IP:       tx_cfg.host_ip <= new_word;
                R_TX_LOCAL_IP:      tx_cfg.local_ip <= new_word;
                R_TX_PORTS:         {tx_cfg.local_port, tx_cfg.host_port} <= new_word;
                R_TX_FORMAT: begin
                    tx_format <= pd_pkg::fmt_t'(new_word[2:0]);
                    tx_two_ch <= new_word[4];
                    tx_ch_sel <= new_word[5];
                end
                R_TX_INTERP:        tx_interp_log2 <= new_word[1:0];
                R_TX_START_LEVEL:   tx_start_level <= new_word;
                R_TX_STATUS_PERIOD: tx_status_period <= new_word;
                default: ;
            endcase
        end

        if (rst) begin
            rx_enable         <= 1'b0;
            rx_link_up        <= 1'b0;
            rx_snapshot       <= 1'b0;
            rx_clear          <= 1'b0;
            rx_snap_mask      <= '0;
            rx_cfg            <= '0;
            rx_cfg.local_port <= 16'd30432;
            rx_payload_len    <= 14'd1440;
            rx_decim_log2     <= '0;
            rx_codec          <= pd_pkg::FMT_CS16;
            rx_codec_ch       <= '0;
            tx_enable         <= 1'b0;
            tx_link_up        <= 1'b0;
            tx_snapshot       <= 1'b0;
            tx_snap_mask      <= '0;
            tx_cfg            <= '0;
            tx_cfg.local_port <= 16'd30434;
            tx_format         <= pd_pkg::FMT_CS16;
            tx_two_ch         <= 1'b0;
            tx_ch_sel         <= 1'b0;
            tx_interp_log2    <= '0;
            tx_start_level    <= 32'(TX_FIFO_BYTES / 2);
            tx_status_period  <= 32'd25000;
        end
    end

    // Read side
    always_comb begin
        case (rd_addr)
            R_ID:               rd_data = ID_VALUE;
            R_VERSION:          rd_data = VERSION_VALUE;
            R_STATUS:           rd_data = {28'd0, rx_snapshot_done && !rx_snap_mask[3],
                                           speed_1g, rx_streaming, rx_armed};
            R_DATAGRAMS_LO:     rd_data = rx_datagrams[31:0];
            R_DATAGRAMS_HI:     rd_data = rx_datagrams[63:32];
            R_BYTES_LO:         rd_data = rx_bytes[31:0];
            R_BYTES_HI:         rd_data = rx_bytes[63:32];
            R_OVERFLOWS_LO:     rd_data = rx_overflows[31:0];
            R_OVERFLOWS_HI:     rd_data = rx_overflows[63:32];
            R_LINUX_FRAMES_LO:  rd_data = rx_linux_frames[31:0];
            R_LINUX_FRAMES_HI:  rd_data = rx_linux_frames[63:32];
            R_LINUX_DROPS_LO:   rd_data = rx_linux_drops[31:0];
            R_LINUX_DROPS_HI:   rd_data = rx_linux_drops[63:32];
            R_FIFO_HWM:         rd_data = rx_fifo_hwm;
            R_FIFO_DEPTH:       rd_data = 32'(RX_FIFO_DEPTH);
            R_CAPS:             rd_data = CAPS_VALUE;
            R_TX_STATUS:        rd_data = {28'd0, tx_snapshot_done && !tx_snap_mask[3],
                                           speed_1g, tx_running, tx_armed};
            R_TX_FIFO_BYTES:    rd_data = 32'(TX_FIFO_BYTES);
            R_TX_DATAGRAMS_LO:  rd_data = tx_in_stats.datagrams[31:0];
            R_TX_DATAGRAMS_HI:  rd_data = tx_in_stats.datagrams[63:32];
            R_TX_BYTES_LO:      rd_data = tx_in_stats.bytes[31:0];
            R_TX_BYTES_HI:      rd_data = tx_in_stats.bytes[63:32];
            R_TX_CONSUMED_LO:   rd_data = tx_out_stats.consumed[31:0];
            R_TX_CONSUMED_HI:   rd_data = tx_out_stats.consumed[63:32];
            R_TX_RECEIVED_LO:   rd_data = tx_in_stats.received[31:0];
            R_TX_RECEIVED_HI:   rd_data = tx_in_stats.received[63:32];
            R_TX_UNDERFLOWS:    rd_data = tx_out_stats.underflows;
            R_TX_GAPS:          rd_data = tx_in_stats.gaps;
            R_TX_LATE:          rd_data = tx_in_stats.late;
            R_TX_DROPS:         rd_data = tx_in_stats.drops;
            R_TX_BAD:           rd_data = tx_in_stats.bad;
            R_TX_FILL:          rd_data = tx_out_stats.fill;
            R_TX_UF_SAMPLES_LO: rd_data = tx_out_stats.underflow_samples[31:0];
            R_TX_UF_SAMPLES_HI: rd_data = tx_out_stats.underflow_samples[63:32];
            default:            rd_data = cfg_word(rd_addr);
        endcase
    end

    // TX_STATUS.running comes from tx_running, which is live; the copy in the snapshot is not.
    logic unused_running;
    assign unused_running = tx_out_stats.running;
endmodule
