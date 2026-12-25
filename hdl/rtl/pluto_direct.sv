// SPDX-License-Identifier: BSD-2-Clause
// The block design cell of pluto-direct: section 6 of docs/design.md.
//
// It sits in the middle of both sample paths and of both GMII directions. Without a session it is
// transparent: util_cpack2 -> axi_dmac, util_upack2 -> util_rfifo, GEM <-> PHY, with the RX
// decimation and format packing always active.
//
// The ports are flat because IP integrator takes neither structs nor packed arrays of more than
// one dimension. Loose signals carry X_INTERFACE_IGNORE: from names such as *_en and *_data Vivado
// would otherwise infer incomplete FIFO interfaces.
module pluto_direct (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_lite_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi_lite, ASSOCIATED_RESET s_axi_lite_rst" *)
    input  logic        s_axi_lite_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_lite_rst RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    input  logic        s_axi_lite_rst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite AWADDR" *)
    (* X_INTERFACE_MODE = "slave" *)
    (* X_INTERFACE_PARAMETER = "PROTOCOL AXI4LITE, ADDR_WIDTH 12, DATA_WIDTH 32" *)
    input  logic [11:0] s_axi_lite_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite AWPROT" *)
    input  logic [2:0]  s_axi_lite_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite AWVALID" *)
    input  logic        s_axi_lite_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite AWREADY" *)
    output logic        s_axi_lite_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite WDATA" *)
    input  logic [31:0] s_axi_lite_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite WSTRB" *)
    input  logic [3:0]  s_axi_lite_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite WVALID" *)
    input  logic        s_axi_lite_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite WREADY" *)
    output logic        s_axi_lite_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite BRESP" *)
    output logic [1:0]  s_axi_lite_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite BVALID" *)
    output logic        s_axi_lite_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite BREADY" *)
    input  logic        s_axi_lite_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite ARADDR" *)
    input  logic [11:0] s_axi_lite_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite ARPROT" *)
    input  logic [2:0]  s_axi_lite_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite ARVALID" *)
    input  logic        s_axi_lite_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite ARREADY" *)
    output logic        s_axi_lite_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite RDATA" *)
    output logic [31:0] s_axi_lite_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite RRESP" *)
    output logic [1:0]  s_axi_lite_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite RVALID" *)
    output logic        s_axi_lite_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_lite RREADY" *)
    input  logic        s_axi_lite_rready,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 smp_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_fifo_wr:m_fifo_wr, ASSOCIATED_RESET smp_rst" *)
    input  logic        smp_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 smp_rst RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    input  logic        smp_rst,

    // util_wfifo
    (* X_INTERFACE_IGNORE = "true" *) input  logic        adc_enable_0,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        adc_enable_1,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        adc_enable_2,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        adc_enable_3,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        adc_valid,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] adc_data_0,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] adc_data_1,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] adc_data_2,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] adc_data_3,

    // util_cpack2 and axi_dmac
    (* X_INTERFACE_IGNORE = "true" *) output logic        pack_enable_0,
    (* X_INTERFACE_IGNORE = "true" *) output logic        pack_enable_1,
    (* X_INTERFACE_IGNORE = "true" *) output logic        pack_enable_2,
    (* X_INTERFACE_IGNORE = "true" *) output logic        pack_enable_3,
    (* X_INTERFACE_IGNORE = "true" *) output logic        pack_valid,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] pack_data_0,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] pack_data_1,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] pack_data_2,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] pack_data_3,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 s_fifo_wr EN" *)
    (* X_INTERFACE_MODE = "slave" *)
    input  logic        s_fifo_wr_en,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 s_fifo_wr DATA" *)
    input  logic [63:0] s_fifo_wr_data,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 s_fifo_wr OVERFLOW" *)
    output logic        s_fifo_wr_overflow,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 m_fifo_wr EN" *)
    (* X_INTERFACE_MODE = "master" *)
    output logic        m_fifo_wr_en,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 m_fifo_wr DATA" *)
    output logic [63:0] m_fifo_wr_data,
    (* X_INTERFACE_INFO = "analog.com:interface:fifo_wr:1.0 m_fifo_wr OVERFLOW" *)
    input  logic        m_fifo_wr_overflow,

    // util_rfifo
    (* X_INTERFACE_IGNORE = "true" *) input  logic        dac_req,
    (* X_INTERFACE_IGNORE = "true" *) output logic        dac_rsp_valid,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] dac_rsp_data_0,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] dac_rsp_data_1,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] dac_rsp_data_2,
    (* X_INTERFACE_IGNORE = "true" *) output logic [15:0] dac_rsp_data_3,

    // util_upack2
    (* X_INTERFACE_IGNORE = "true" *) output logic        upack_rd_en,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        upack_rd_valid,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] upack_rd_data_0,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] upack_rd_data_1,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] upack_rd_data_2,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [15:0] upack_rd_data_3,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 gmii_tx_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_RESET gmii_tx_rst" *)
    input  logic        gmii_tx_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 gmii_tx_rst RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    input  logic        gmii_tx_rst,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [7:0]  gem_txd,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        gem_tx_en,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        gem_tx_er,
    (* X_INTERFACE_IGNORE = "true" *) output logic [7:0]  phy_txd,
    (* X_INTERFACE_IGNORE = "true" *) output logic        phy_tx_en,
    (* X_INTERFACE_IGNORE = "true" *) output logic        phy_tx_er,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 gmii_rx_clk CLK" *)
    input  logic        gmii_rx_clk,
    (* X_INTERFACE_IGNORE = "true" *) input  logic [7:0]  phy_rxd,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        phy_rx_dv,
    (* X_INTERFACE_IGNORE = "true" *) input  logic        phy_rx_er,
    (* X_INTERFACE_IGNORE = "true" *) output logic [7:0]  gem_rxd,
    (* X_INTERFACE_IGNORE = "true" *) output logic        gem_rx_dv,
    (* X_INTERFACE_IGNORE = "true" *) output logic        gem_rx_er,

    // asynchronous, from gmii_to_rgmii
    (* X_INTERFACE_IGNORE = "true" *) input  logic [1:0]  speed_mode
);
    import pd_pkg::*;

    localparam int RX_FIFO_DEPTH = 4096;  // 64-bit words
    localparam int TX_FIFO_AW    = 15;

    logic unused_prot;
    assign unused_prot = ^{s_axi_lite_awprot, s_axi_lite_arprot};

    // ---------------------------------------------------------------- registers (axi)

    logic         rx_enable, rx_link_up, rx_snapshot, rx_clear;
    net_cfg_t     rx_cfg;
    logic [13:0]  rx_payload_len;
    logic [1:0]   rx_decim_log2;
    fmt_t         rx_codec;
    logic [1:0]   rx_codec_ch;
    logic         rx_armed, rx_streaming, rx_snapshot_done;
    logic [63:0]  rx_datagrams, rx_bytes, rx_overflows, rx_linux_frames, rx_linux_drops;
    logic [31:0]  rx_fifo_hwm;

    logic         tx_enable, tx_link_up, tx_snapshot;
    net_cfg_t     tx_cfg;
    fmt_t         tx_format;
    logic         tx_two_ch, tx_ch_sel;
    logic [1:0]   tx_interp_log2;
    logic [31:0]  tx_start_level, tx_status_period;
    logic         tx_armed, tx_running, tx_snapshot_done;
    tx_in_stats_t  tx_in_stats;
    tx_out_stats_t tx_out_stats;

    pd_regs #(
        .RX_FIFO_DEPTH(RX_FIFO_DEPTH),
        .TX_FIFO_BYTES(8 << TX_FIFO_AW)
    ) u_regs (
        .clk              (s_axi_lite_clk),
        .rst              (s_axi_lite_rst),
        .s_axi_awaddr     (s_axi_lite_awaddr),
        .s_axi_awvalid    (s_axi_lite_awvalid),
        .s_axi_awready    (s_axi_lite_awready),
        .s_axi_wdata      (s_axi_lite_wdata),
        .s_axi_wstrb      (s_axi_lite_wstrb),
        .s_axi_wvalid     (s_axi_lite_wvalid),
        .s_axi_wready     (s_axi_lite_wready),
        .s_axi_bresp      (s_axi_lite_bresp),
        .s_axi_bvalid     (s_axi_lite_bvalid),
        .s_axi_bready     (s_axi_lite_bready),
        .s_axi_araddr     (s_axi_lite_araddr),
        .s_axi_arvalid    (s_axi_lite_arvalid),
        .s_axi_arready    (s_axi_lite_arready),
        .s_axi_rdata      (s_axi_lite_rdata),
        .s_axi_rresp      (s_axi_lite_rresp),
        .s_axi_rvalid     (s_axi_lite_rvalid),
        .s_axi_rready     (s_axi_lite_rready),
        .speed_mode       (speed_mode),
        .rx_enable        (rx_enable),
        .rx_link_up       (rx_link_up),
        .rx_snapshot      (rx_snapshot),
        .rx_clear         (rx_clear),
        .rx_cfg           (rx_cfg),
        .rx_payload_len   (rx_payload_len),
        .rx_decim_log2    (rx_decim_log2),
        .rx_codec         (rx_codec),
        .rx_codec_ch      (rx_codec_ch),
        .rx_armed         (rx_armed),
        .rx_streaming     (rx_streaming),
        .rx_snapshot_done (rx_snapshot_done),
        .rx_datagrams     (rx_datagrams),
        .rx_bytes         (rx_bytes),
        .rx_overflows     (rx_overflows),
        .rx_linux_frames  (rx_linux_frames),
        .rx_linux_drops   (rx_linux_drops),
        .rx_fifo_hwm      (rx_fifo_hwm),
        .tx_enable        (tx_enable),
        .tx_link_up       (tx_link_up),
        .tx_snapshot      (tx_snapshot),
        .tx_cfg           (tx_cfg),
        .tx_format        (tx_format),
        .tx_two_ch        (tx_two_ch),
        .tx_ch_sel        (tx_ch_sel),
        .tx_interp_log2   (tx_interp_log2),
        .tx_start_level   (tx_start_level),
        .tx_status_period (tx_status_period),
        .tx_armed         (tx_armed),
        .tx_running       (tx_running),
        .tx_snapshot_done (tx_snapshot_done),
        .tx_in_stats      (tx_in_stats),
        .tx_out_stats     (tx_out_stats)
    );

    // ---------------------------------------------------------------- RX samples (smp)

    logic [1:0] decim_log2_smp;
    pd_sync #(.WIDTH(2)) u_sync_decim (.clk(smp_clk), .d(rx_decim_log2), .q(decim_log2_smp));

    logic             smp_valid;
    logic [3:0][15:0] smp_data;

    pd_rx_frontend u_rx_frontend (
        .clk         (smp_clk),
        .rst         (smp_rst),
        .decim_log2  (decim_log2_smp),
        .in_enable   ({adc_enable_3, adc_enable_2, adc_enable_1, adc_enable_0}),
        .in_valid    (adc_valid),
        .in_data     ({adc_data_3, adc_data_2, adc_data_1, adc_data_0}),
        .pack_enable ({pack_enable_3, pack_enable_2, pack_enable_1, pack_enable_0}),
        .pack_valid  (pack_valid),
        .pack_data   ({pack_data_3, pack_data_2, pack_data_1, pack_data_0}),
        .smp_valid   (smp_valid),
        .smp_data    (smp_data)
    );

    // While the streamer owns the words, the DMA gets none and cannot report an overflow
    logic smp_gate;
    assign m_fifo_wr_en       = s_fifo_wr_en && !smp_gate;
    assign m_fifo_wr_data     = s_fifo_wr_data;
    assign s_fifo_wr_overflow = m_fifo_wr_overflow && !smp_gate;

    // ADLNS goes around util_cpack2, which only interleaves samples of whole rails
    logic        chunk_run;
    logic [2:0]  codec_smp;
    logic [1:0]  codec_ch_smp;
    logic [10:0] codec_words;
    logic        codec_on, codec_valid;
    logic [63:0] codec_data;

    pd_sync #(.WIDTH(16)) u_sync_codec (
        .clk(smp_clk),
        .d({rx_codec, rx_codec_ch, rx_payload_len[13:3]}),
        .q({codec_smp, codec_ch_smp, codec_words})
    );
    assign codec_on = codec_smp == FMT_AD8 || codec_smp == FMT_AD6;

    pd_adlns_enc u_rx_adlns (
        .clk           (smp_clk),
        .run           (chunk_run && codec_on),
        .six           (codec_smp == FMT_AD6),
        .channels      (codec_ch_smp),
        .payload_words (codec_words),
        .in_valid      (smp_valid),
        .in_data       (smp_data),
        .out_valid     (codec_valid),
        .out_data      (codec_data)
    );

    // ---------------------------------------------------------------- RX streamer

    logic        rx_pending, rx_allowed, rx_go, rx_tx_en;
    logic [7:0]  rx_txd;
    logic        arb_clear;
    logic [63:0] arb_linux_frames, arb_linux_drops;

    pd_rx_stream #(
        .FIFO_DEPTH(RX_FIFO_DEPTH)
    ) u_rx_stream (
        .axi_clk          (s_axi_lite_clk),
        .axi_rst          (s_axi_lite_rst),
        .enable           (rx_enable),
        .link_up          (rx_link_up),
        .clear            (rx_clear),
        .snapshot         (rx_snapshot),
        .cfg              (rx_cfg),
        .payload_len      (rx_payload_len),
        .speed_mode       (speed_mode),
        .armed            (rx_armed),
        .streaming        (rx_streaming),
        .snapshot_done    (rx_snapshot_done),
        .datagrams        (rx_datagrams),
        .bytes            (rx_bytes),
        .overflows        (rx_overflows),
        .linux_frames     (rx_linux_frames),
        .linux_drops      (rx_linux_drops),
        .fifo_hwm         (rx_fifo_hwm),
        .smp_clk          (smp_clk),
        .smp_rst          (smp_rst),
        .s_valid          (codec_on ? codec_valid : s_fifo_wr_en),
        .s_data           (codec_on ? codec_data : s_fifo_wr_data),
        .smp_gate         (smp_gate),
        .chunk_run        (chunk_run),
        .gtx_clk          (gmii_tx_clk),
        .gtx_rst          (gmii_tx_rst),
        .pending          (rx_pending),
        .allowed          (rx_allowed),
        .go               (rx_go),
        .txd              (rx_txd),
        .tx_en            (rx_tx_en),
        .arb_clear        (arb_clear),
        .arb_linux_frames (arb_linux_frames),
        .arb_linux_drops  (arb_linux_drops)
    );

    // ---------------------------------------------------------------- TX path

    logic       st_pending, st_allowed, st_go, st_tx_en;
    logic [7:0] st_txd;

    pd_tx_session #(
        .FIFO_AW(TX_FIFO_AW)
    ) u_tx_session (
        .axi_clk        (s_axi_lite_clk),
        .axi_rst        (s_axi_lite_rst),
        .enable         (tx_enable),
        .link_up        (tx_link_up),
        .snapshot       (tx_snapshot),
        .cfg            (tx_cfg),
        .format         (tx_format),
        .two_ch         (tx_two_ch),
        .ch_sel         (tx_ch_sel),
        .interp_log2    (tx_interp_log2),
        .start_level    (tx_start_level),
        .status_period  (tx_status_period),
        .armed          (tx_armed),
        .running        (tx_running),
        .snapshot_done  (tx_snapshot_done),
        .in_stats       (tx_in_stats),
        .out_stats      (tx_out_stats),
        .speed_mode     (speed_mode),
        .grx_clk        (gmii_rx_clk),
        .phy_rxd        (phy_rxd),
        .phy_rx_dv      (phy_rx_dv),
        .phy_rx_er      (phy_rx_er),
        .gem_rxd        (gem_rxd),
        .gem_rx_dv      (gem_rx_dv),
        .gem_rx_er      (gem_rx_er),
        .smp_clk        (smp_clk),
        .smp_rst        (smp_rst),
        .dac_req        (dac_req),
        .dac_rsp_valid  (dac_rsp_valid),
        .dac_rsp_data   ({dac_rsp_data_3, dac_rsp_data_2, dac_rsp_data_1, dac_rsp_data_0}),
        .upack_rd_en    (upack_rd_en),
        .upack_rd_valid (upack_rd_valid),
        .upack_rd_data  ({upack_rd_data_3, upack_rd_data_2, upack_rd_data_1, upack_rd_data_0}),
        .gtx_clk        (gmii_tx_clk),
        .gtx_rst        (gmii_tx_rst),
        .st_pending     (st_pending),
        .st_allowed     (st_allowed),
        .st_go          (st_go),
        .st_txd         (st_txd),
        .st_tx_en       (st_tx_en)
    );

    // ---------------------------------------------------------------- GMII transmit (gtx)

    pd_gmii_arb u_arb (
        .clk          (gmii_tx_clk),
        .rst          (gmii_tx_rst),
        .gem_txd      (gem_txd),
        .gem_tx_en    (gem_tx_en),
        .gem_tx_er    (gem_tx_er),
        .phy_txd      (phy_txd),
        .phy_tx_en    (phy_tx_en),
        .phy_tx_er    (phy_tx_er),
        .st_pending   (st_pending),
        .st_allowed   (st_allowed),
        .st_go        (st_go),
        .st_txd       (st_txd),
        .st_tx_en     (st_tx_en),
        .rx_pending   (rx_pending),
        .rx_allowed   (rx_allowed),
        .rx_go        (rx_go),
        .rx_txd       (rx_txd),
        .rx_tx_en     (rx_tx_en),
        .clear        (arb_clear),
        .linux_frames (arb_linux_frames),
        .linux_drops  (arb_linux_drops)
    );
endmodule
