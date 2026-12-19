// SPDX-License-Identifier: MIT
// Board top of PlutoSky R2: pads, EMIO GPIO mapping and the ADF4001 reference PLL around the
// block design. The EMIO map is the one of the Maia/Tezuka design with the PL streamer.
module system_top (
    output wire         MDIO_PHY_mdc,
    inout  wire         MDIO_PHY_mdio_io,
    input  wire  [3:0]  RGMII_rd,
    input  wire         RGMII_rx_ctl,
    input  wire         RGMII_rxc,
    output wire  [3:0]  RGMII_td,
    output wire         RGMII_tx_ctl,
    output wire         RGMII_txc,

    inout  wire  [14:0] ddr_addr,
    inout  wire  [2:0]  ddr_ba,
    inout  wire         ddr_cas_n,
    inout  wire         ddr_ck_n,
    inout  wire         ddr_ck_p,
    inout  wire         ddr_cke,
    inout  wire         ddr_cs_n,
    inout  wire  [3:0]  ddr_dm,
    inout  wire  [31:0] ddr_dq,
    inout  wire  [3:0]  ddr_dqs_n,
    inout  wire  [3:0]  ddr_dqs_p,
    inout  wire         ddr_odt,
    inout  wire         ddr_ras_n,
    inout  wire         ddr_reset_n,
    inout  wire         ddr_we_n,

    inout  wire         fixed_io_ddr_vrn,
    inout  wire         fixed_io_ddr_vrp,
    inout  wire  [53:0] fixed_io_mio,
    inout  wire         fixed_io_ps_clk,
    inout  wire         fixed_io_ps_porb,
    inout  wire         fixed_io_ps_srstb,

    input  wire         rx_clk_in_p,
    input  wire         rx_clk_in_n,
    input  wire         rx_frame_in_p,
    input  wire         rx_frame_in_n,
    input  wire  [5:0]  rx_data_in_p,
    input  wire  [5:0]  rx_data_in_n,
    output wire         tx_clk_out_p,
    output wire         tx_clk_out_n,
    output wire         tx_frame_out_p,
    output wire         tx_frame_out_n,
    output wire  [5:0]  tx_data_out_p,
    output wire  [5:0]  tx_data_out_n,

    output wire         enable,
    output wire         txnrx,

    inout  wire         gpio_resetb,
    inout  wire         gpio_en_agc,
    inout  wire  [3:0]  gpio_ctl,
    inout  wire  [7:0]  gpio_status,

    output wire         spi_csn,
    output wire         spi_clk,
    output wire         spi_mosi,
    input  wire         spi_miso,

    output wire         pll_le,
    output wire         pll_clk,
    output wire         pll_mosi,
    input  wire         pll_muxout,
    input  wire         i_clk           // 40 MHz from the VCTCXO
);
    logic [63:0] gpio_i;
    logic [63:0] gpio_o;
    logic [63:0] gpio_t;

    logic        ref_present;
    logic        ref_use;
    logic        pll_cp_active;
    logic [15:0] ref_count;

    // EMIO GPIO n is Linux gpio 54 + n.
    //   0-13  AD9361 control pins
    //   15/16 up_enable, up_txnrx
    //   32    force the external reference, 34 force the internal one, neither: auto-detect
    //   33    10 MHz present, 35 charge pump active, 51:36 edge count
    //   63    1: this bitstream has the PL streamer (read by the iqnet driver)
    // The other bits read back the output register or 0.
    assign gpio_i[63]    = 1'b1;
    assign gpio_i[62:52] = gpio_o[62:52];
    assign gpio_i[51:36] = ref_count;
    assign gpio_i[35]    = pll_cp_active;
    assign gpio_i[34]    = gpio_o[34];
    assign gpio_i[33]    = ref_present;
    assign gpio_i[32:31] = gpio_o[32:31];
    assign gpio_i[30:17] = '0;
    assign gpio_i[16:14] = gpio_o[16:14];

    assign ref_use = !gpio_o[34] && (gpio_o[32] || ref_present);

    // AD9361 control pins
    for (genvar i = 0; i < 8; i++) begin : g_gpio_status
        assign gpio_status[i] = gpio_t[i] ? 1'bz : gpio_o[i];
    end
    for (genvar i = 0; i < 4; i++) begin : g_gpio_ctl
        assign gpio_ctl[i] = gpio_t[8+i] ? 1'bz : gpio_o[8+i];
    end
    assign gpio_en_agc  = gpio_t[12] ? 1'bz : gpio_o[12];
    assign gpio_resetb  = gpio_t[13] ? 1'bz : gpio_o[13];
    assign gpio_i[13:0] = {gpio_resetb, gpio_en_agc, gpio_ctl, gpio_status};

    system_wrapper i_system_wrapper (
        .MDIO_PHY_mdc      (MDIO_PHY_mdc),
        .MDIO_PHY_mdio_io  (MDIO_PHY_mdio_io),
        .RGMII_rd          (RGMII_rd),
        .RGMII_rx_ctl      (RGMII_rx_ctl),
        .RGMII_rxc         (RGMII_rxc),
        .RGMII_td          (RGMII_td),
        .RGMII_tx_ctl      (RGMII_tx_ctl),
        .RGMII_txc         (RGMII_txc),
        .ddr_addr          (ddr_addr),
        .ddr_ba            (ddr_ba),
        .ddr_cas_n         (ddr_cas_n),
        .ddr_ck_n          (ddr_ck_n),
        .ddr_ck_p          (ddr_ck_p),
        .ddr_cke           (ddr_cke),
        .ddr_cs_n          (ddr_cs_n),
        .ddr_dm            (ddr_dm),
        .ddr_dq            (ddr_dq),
        .ddr_dqs_n         (ddr_dqs_n),
        .ddr_dqs_p         (ddr_dqs_p),
        .ddr_odt           (ddr_odt),
        .ddr_ras_n         (ddr_ras_n),
        .ddr_reset_n       (ddr_reset_n),
        .ddr_we_n          (ddr_we_n),
        .enable            (enable),
        .fixed_io_ddr_vrn  (fixed_io_ddr_vrn),
        .fixed_io_ddr_vrp  (fixed_io_ddr_vrp),
        .fixed_io_mio      (fixed_io_mio),
        .fixed_io_ps_clk   (fixed_io_ps_clk),
        .fixed_io_ps_porb  (fixed_io_ps_porb),
        .fixed_io_ps_srstb (fixed_io_ps_srstb),
        .gpio_i            (gpio_i),
        .gpio_o            (gpio_o),
        .gpio_t            (gpio_t),
        .rx_clk_in_p       (rx_clk_in_p),
        .rx_clk_in_n       (rx_clk_in_n),
        .rx_data_in_p      (rx_data_in_p),
        .rx_data_in_n      (rx_data_in_n),
        .rx_frame_in_p     (rx_frame_in_p),
        .rx_frame_in_n     (rx_frame_in_n),
        .spi0_clk_i        (1'b0),
        .spi0_clk_o        (spi_clk),
        .spi0_csn_0_o      (spi_csn),
        .spi0_csn_1_o      (),
        .spi0_csn_2_o      (),
        .spi0_csn_i        (1'b1),
        .spi0_sdi_i        (spi_miso),
        .spi0_sdo_i        (1'b0),
        .spi0_sdo_o        (spi_mosi),
        .tx_clk_out_p      (tx_clk_out_p),
        .tx_clk_out_n      (tx_clk_out_n),
        .tx_data_out_p     (tx_data_out_p),
        .tx_data_out_n     (tx_data_out_n),
        .tx_frame_out_p    (tx_frame_out_p),
        .tx_frame_out_n    (tx_frame_out_n),
        .txnrx             (txnrx),
        .up_enable         (gpio_o[15]),
        .up_txnrx          (gpio_o[16])
    );

    // 5 MHz clock of the ADF4001 programmer
    logic [2:0] div_cnt = '0;
    logic       adf4001_spi_clk = 1'b0;

    always_ff @(posedge i_clk) begin
        div_cnt <= div_cnt + 1'b1;
        if (div_cnt == 3'd3) adf4001_spi_clk <= 1'b1;
        else if (div_cnt == 3'd7) adf4001_spi_clk <= 1'b0;
    end

    adf4001_init u_adf4001_init (
        .clk       (adf4001_spi_clk),
        .ext_ref_en(ref_use),
        .spi_le    (pll_le),
        .spi_sclk  (pll_clk),
        .spi_mosi  (pll_mosi),
        .cp_active (pll_cp_active)
    );

    adf4001_refdet u_adf4001_refdet (
        .clk    (i_clk),
        .muxout (pll_muxout),
        .present(ref_present),
        .count  (ref_count)
    );
endmodule
