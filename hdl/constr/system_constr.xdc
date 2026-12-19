# SPDX-License-Identifier: MIT
# Board constraints of PlutoSky R2 (XC7Z020-2CLG484): pins, clocks and the crossings of
# system_top. Pin assignments follow PlutoSky-R2-schematic.pdf.

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

# AD9361 LVDS interface, bank 13. It is a high range bank: LVDS_25, not LVDS.
set_property -dict {PACKAGE_PIN AA7  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports rx_clk_in_p]
set_property -dict {PACKAGE_PIN AA6  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports rx_clk_in_n]
set_property -dict {PACKAGE_PIN AA9  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports rx_frame_in_p]
set_property -dict {PACKAGE_PIN AA8  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports rx_frame_in_n]
set_property -dict {PACKAGE_PIN AB10 IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[0]}]
set_property -dict {PACKAGE_PIN AB9  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[0]}]
set_property -dict {PACKAGE_PIN Y11  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[1]}]
set_property -dict {PACKAGE_PIN Y10  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[1]}]
set_property -dict {PACKAGE_PIN AA11 IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[2]}]
set_property -dict {PACKAGE_PIN AB11 IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[2]}]
set_property -dict {PACKAGE_PIN V12  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[3]}]
set_property -dict {PACKAGE_PIN W12  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[3]}]
set_property -dict {PACKAGE_PIN AA12 IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[4]}]
set_property -dict {PACKAGE_PIN AB12 IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[4]}]
set_property -dict {PACKAGE_PIN W11  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_p[5]}]
set_property -dict {PACKAGE_PIN W10  IOSTANDARD LVDS_25 DIFF_TERM TRUE} [get_ports {rx_data_in_n[5]}]
set_property -dict {PACKAGE_PIN Y6   IOSTANDARD LVDS_25} [get_ports tx_clk_out_p]
set_property -dict {PACKAGE_PIN Y5   IOSTANDARD LVDS_25} [get_ports tx_clk_out_n]
set_property -dict {PACKAGE_PIN Y9   IOSTANDARD LVDS_25} [get_ports tx_frame_out_p]
set_property -dict {PACKAGE_PIN Y8   IOSTANDARD LVDS_25} [get_ports tx_frame_out_n]
set_property -dict {PACKAGE_PIN Y4   IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[0]}]
set_property -dict {PACKAGE_PIN AA4  IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[0]}]
set_property -dict {PACKAGE_PIN AB2  IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[1]}]
set_property -dict {PACKAGE_PIN AB1  IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[1]}]
set_property -dict {PACKAGE_PIN W6   IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[2]}]
set_property -dict {PACKAGE_PIN W5   IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[2]}]
set_property -dict {PACKAGE_PIN V5   IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[3]}]
set_property -dict {PACKAGE_PIN V4   IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[3]}]
set_property -dict {PACKAGE_PIN T4   IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[4]}]
set_property -dict {PACKAGE_PIN U4   IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[4]}]
set_property -dict {PACKAGE_PIN AB5  IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[5]}]
set_property -dict {PACKAGE_PIN AB4  IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[5]}]

# AD9361 control
set_property -dict {PACKAGE_PIN R7   IOSTANDARD LVCMOS25} [get_ports {gpio_ctl[0]}]
set_property -dict {PACKAGE_PIN V7   IOSTANDARD LVCMOS25} [get_ports {gpio_ctl[1]}]
set_property -dict {PACKAGE_PIN W7   IOSTANDARD LVCMOS25} [get_ports {gpio_ctl[2]}]
set_property -dict {PACKAGE_PIN V9   IOSTANDARD LVCMOS25} [get_ports {gpio_ctl[3]}]
set_property -dict {PACKAGE_PIN U6   IOSTANDARD LVCMOS25} [get_ports {gpio_status[0]}]
set_property -dict {PACKAGE_PIN T6   IOSTANDARD LVCMOS25} [get_ports {gpio_status[1]}]
set_property -dict {PACKAGE_PIN AB6  IOSTANDARD LVCMOS25} [get_ports {gpio_status[2]}]
set_property -dict {PACKAGE_PIN U7   IOSTANDARD LVCMOS25} [get_ports {gpio_status[3]}]
set_property -dict {PACKAGE_PIN AB7  IOSTANDARD LVCMOS25} [get_ports {gpio_status[4]}]
set_property -dict {PACKAGE_PIN U5   IOSTANDARD LVCMOS25} [get_ports {gpio_status[5]}]
set_property -dict {PACKAGE_PIN R6   IOSTANDARD LVCMOS25} [get_ports {gpio_status[6]}]
set_property -dict {PACKAGE_PIN P16  IOSTANDARD LVCMOS25} [get_ports {gpio_status[7]}]
set_property -dict {PACKAGE_PIN T18  IOSTANDARD LVCMOS25} [get_ports gpio_en_agc]
set_property -dict {PACKAGE_PIN U11  IOSTANDARD LVCMOS25} [get_ports gpio_resetb]
set_property -dict {PACKAGE_PIN W8   IOSTANDARD LVCMOS25} [get_ports enable]
set_property -dict {PACKAGE_PIN R16  IOSTANDARD LVCMOS25} [get_ports txnrx]
set_property -dict {PACKAGE_PIN V10  IOSTANDARD LVCMOS25 PULLTYPE PULLUP} [get_ports spi_csn]
set_property -dict {PACKAGE_PIN U12  IOSTANDARD LVCMOS25} [get_ports spi_clk]
set_property -dict {PACKAGE_PIN U10  IOSTANDARD LVCMOS25} [get_ports spi_mosi]
set_property -dict {PACKAGE_PIN U9   IOSTANDARD LVCMOS25} [get_ports spi_miso]

# RTL8211F Ethernet PHY, bank 35
set_property -dict {PACKAGE_PIN B19  IOSTANDARD LVCMOS25} [get_ports RGMII_rxc]
set_property -dict {PACKAGE_PIN C18  IOSTANDARD LVCMOS25} [get_ports RGMII_rx_ctl]
set_property -dict {PACKAGE_PIN A21  IOSTANDARD LVCMOS25} [get_ports {RGMII_rd[0]}]
set_property -dict {PACKAGE_PIN A19  IOSTANDARD LVCMOS25} [get_ports {RGMII_rd[1]}]
set_property -dict {PACKAGE_PIN A18  IOSTANDARD LVCMOS25} [get_ports {RGMII_rd[2]}]
set_property -dict {PACKAGE_PIN A22  IOSTANDARD LVCMOS25} [get_ports {RGMII_rd[3]}]
set_property -dict {PACKAGE_PIN D18  IOSTANDARD LVCMOS25} [get_ports RGMII_txc]
set_property -dict {PACKAGE_PIN C17  IOSTANDARD LVCMOS25} [get_ports RGMII_tx_ctl]
set_property -dict {PACKAGE_PIN A17  IOSTANDARD LVCMOS25} [get_ports {RGMII_td[0]}]
set_property -dict {PACKAGE_PIN B17  IOSTANDARD LVCMOS25} [get_ports {RGMII_td[1]}]
set_property -dict {PACKAGE_PIN A16  IOSTANDARD LVCMOS25} [get_ports {RGMII_td[2]}]
set_property -dict {PACKAGE_PIN B16  IOSTANDARD LVCMOS25} [get_ports {RGMII_td[3]}]
set_property -dict {PACKAGE_PIN C15  IOSTANDARD LVCMOS25} [get_ports MDIO_PHY_mdc]
set_property -dict {PACKAGE_PIN B15  IOSTANDARD LVCMOS25} [get_ports MDIO_PHY_mdio_io]

# ADF4001 PLL and the 40 MHz VCTCXO, bank 33
set_property -dict {PACKAGE_PIN AB22 IOSTANDARD LVCMOS33} [get_ports pll_le]
set_property -dict {PACKAGE_PIN AB21 IOSTANDARD LVCMOS33} [get_ports pll_clk]
set_property -dict {PACKAGE_PIN AA21 IOSTANDARD LVCMOS33} [get_ports pll_mosi]
set_property -dict {PACKAGE_PIN AA22 IOSTANDARD LVCMOS33} [get_ports pll_muxout]
set_property -dict {PACKAGE_PIN Y19  IOSTANDARD LVCMOS33} [get_ports i_clk]

# Clocks. clk_fpga_0 (100 MHz) and clk_fpga_1 (200 MHz) come from the constraints of the PS7 IP.

create_clock -name rx_clk -period 4.000 [get_ports rx_clk_in_p]
create_clock -name RGMII_rxc -period 8.000 [get_ports RGMII_rxc]
create_clock -name clk_40m -period 25.000 [get_ports i_clk]
create_clock -name spi0_clk -period 40.000 [get_pins -hier */EMIOSPI0SCLKO]

# util_clkdiv divides by 2 only with one channel, when the LVDS clock is at most 122.88 MHz, so
# the sample clock never exceeds 61.44 MHz. Derived from rx_clk (the 2 channel rate) it would be
# timed at 125 MHz.
create_generated_clock -name clk_div_sel_1_s -divide_by 4 \
    -source [get_pins i_system_wrapper/system_i/util_ad9361_divclk/inst/clk_divide_sel_1/I] \
    [get_pins i_system_wrapper/system_i/util_ad9361_divclk/inst/clk_divide_sel_1/O]
set_clock_groups -logically_exclusive \
    -group [get_clocks -of_objects \
        [get_pins i_system_wrapper/system_i/util_ad9361_divclk/inst/clk_divide_sel_0/O]] \
    -group [get_clocks clk_div_sel_1_s]

# ADF4001 MUXOUT = R divider output (10 MHz with the reference present). AA22 is not clock
# capable; at 10 MHz general routing to the BUFG is fine.
create_clock -name pll_muxout -period 50.000 [get_ports pll_muxout]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_ports pll_muxout]]
set_clock_groups -asynchronous -group [get_clocks clk_40m] -group [get_clocks pll_muxout]

create_generated_clock -name adf4001_spi_clk -divide_by 8 -source [get_ports i_clk] \
    [get_pins adf4001_spi_clk_reg/Q]
set_false_path -to [get_pins {u_adf4001_init/ext_ref_sync_reg[0]/D}]

# Quasi-static controls of axi_ad9361 (reset release, data rate) with a large fan-out
set_false_path -from [get_pins \
    {i_system_wrapper/system_i/axi_ad9361/inst/i_rx/i_up_adc_common/i_xfer_cntrl/d_data_cntrl_int_reg[0]/C}]
set_false_path -from [get_pins \
    {i_system_wrapper/system_i/axi_ad9361/inst/i_tx/i_up_dac_common/i_xfer_cntrl/d_data_cntrl_int_reg[0]/C}]
set_false_path -from [get_pins \
    {i_system_wrapper/system_i/axi_ad9361/inst/i_tx/i_up_dac_common/i_xfer_cntrl/d_data_cntrl_int_reg[1]/C}]
