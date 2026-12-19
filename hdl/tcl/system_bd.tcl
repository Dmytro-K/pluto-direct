# SPDX-License-Identifier: MIT
# Block design "system": PS7, RGMII, axi_ad9361 with its FIFOs and DMAs, and the pluto_direct
# core in the middle of both sample paths and both GMII directions. Addresses, interrupts and the
# PS7 setup are the ones the Tezuka device tree and FSBL expect.

# connect <pin or port> <pin or port>... : one net
proc connect {args} {
    set objects {}
    foreach name $args {
        set object [get_bd_pins -quiet $name]
        if {$object eq ""} {
            set object [get_bd_ports -quiet $name]
        }
        if {$object eq ""} {
            error "system_bd.tcl: no pin or port $name"
        }
        lappend objects $object
    }
    connect_bd_net {*}$objects
}

proc connect_intf {a b} {
    set objects {}
    foreach name [list $a $b] {
        set object [get_bd_intf_pins -quiet $name]
        if {$object eq ""} {
            set object [get_bd_intf_ports -quiet $name]
        }
        if {$object eq ""} {
            error "system_bd.tcl: no interface $name"
        }
        lappend objects $object
    }
    connect_bd_intf_net {*}$objects
}

proc add_ip {vlnv name {params {}}} {
    set cell [create_bd_cell -type ip -vlnv $vlnv $name]
    foreach {key value} $params {
        set_property CONFIG.$key $value $cell
    }
}

# Ports

create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddrx_rtl:1.0 ddr
create_bd_intf_port -mode Master \
    -vlnv xilinx.com:display_processing_system7:fixedio_rtl:1.0 fixed_io
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:mdio_rtl:1.0 MDIO_PHY
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:rgmii_rtl:1.0 RGMII

create_bd_port -dir I -from 63 -to 0 gpio_i
create_bd_port -dir O -from 63 -to 0 gpio_o
create_bd_port -dir O -from 63 -to 0 gpio_t

foreach port {spi0_csn_i spi0_clk_i spi0_sdo_i spi0_sdi_i up_enable up_txnrx
        rx_clk_in_p rx_clk_in_n rx_frame_in_p rx_frame_in_n} {
    create_bd_port -dir I $port
}
foreach port {spi0_csn_2_o spi0_csn_1_o spi0_csn_0_o spi0_clk_o spi0_sdo_o enable txnrx
        tx_clk_out_p tx_clk_out_n tx_frame_out_p tx_frame_out_n} {
    create_bd_port -dir O $port
}
foreach port {rx_data_in_p rx_data_in_n} {
    create_bd_port -dir I -from 5 -to 0 $port
}
foreach port {tx_data_out_p tx_data_out_n} {
    create_bd_port -dir O -from 5 -to 0 $port
}

# Processing system

source [file join [file dirname [file normalize [info script]]] ps7.tcl]

connect_intf sys_ps7/DDR ddr
connect_intf sys_ps7/FIXED_IO fixed_io
connect gpio_i sys_ps7/GPIO_I
connect gpio_o sys_ps7/GPIO_O
connect gpio_t sys_ps7/GPIO_T

connect spi0_csn_2_o sys_ps7/SPI0_SS2_O
connect spi0_csn_1_o sys_ps7/SPI0_SS1_O
connect spi0_csn_0_o sys_ps7/SPI0_SS_O
connect spi0_csn_i sys_ps7/SPI0_SS_I
connect spi0_clk_i sys_ps7/SPI0_SCLK_I
connect spi0_clk_o sys_ps7/SPI0_SCLK_O
connect spi0_sdo_i sys_ps7/SPI0_MOSI_I
connect spi0_sdo_o sys_ps7/SPI0_MOSI_O
connect spi0_sdi_i sys_ps7/SPI0_MISO_I

add_ip xilinx.com:ip:xlconstant const_0 {CONST_WIDTH 1 CONST_VAL 0}

# 100 MHz AXI domain

add_ip xilinx.com:ip:proc_sys_reset sys_rstgen {C_EXT_RST_WIDTH 1}
connect sys_ps7/FCLK_CLK0 sys_rstgen/slowest_sync_clk
connect sys_ps7/FCLK_RESET0_N sys_rstgen/ext_reset_in

# AD9361 interface. The LVDS clock is 4x the sample rate with 2 channels, 2x with 1 channel;
# util_clkdiv makes the sample clock of everything up to the DMAs from it.

add_ip analog.com:user:axi_ad9361 axi_ad9361 {
    ID 0 CMOS_OR_LVDS_N 0 MODE_1R1T 0 ADC_INIT_DELAY 30 TDD_DISABLE 1 DAC_DDS_DISABLE 0
}
foreach port {rx_clk_in_p rx_clk_in_n rx_frame_in_p rx_frame_in_n rx_data_in_p rx_data_in_n
        tx_clk_out_p tx_clk_out_n tx_frame_out_p tx_frame_out_n tx_data_out_p tx_data_out_n
        enable txnrx up_enable up_txnrx} {
    connect $port axi_ad9361/$port
}
connect const_0/dout axi_ad9361/tdd_sync
connect sys_ps7/FCLK_CLK1 axi_ad9361/delay_clk

add_ip xilinx.com:ip:xlconcat util_ad9361_divclk_sel_concat {NUM_PORTS 2}
add_ip xilinx.com:ip:util_reduced_logic util_ad9361_divclk_sel {C_SIZE 2}
add_ip analog.com:user:util_clkdiv util_ad9361_divclk {SEL_0_DIV 4 SEL_1_DIV 2}
connect axi_ad9361/adc_r1_mode util_ad9361_divclk_sel_concat/In0
connect axi_ad9361/dac_r1_mode util_ad9361_divclk_sel_concat/In1
connect util_ad9361_divclk_sel_concat/dout util_ad9361_divclk_sel/Op1
connect util_ad9361_divclk_sel/Res util_ad9361_divclk/clk_sel

add_ip xilinx.com:ip:proc_sys_reset util_ad9361_divclk_reset
connect sys_rstgen/peripheral_aresetn util_ad9361_divclk_reset/ext_reset_in

add_ip analog.com:user:util_wfifo util_ad9361_adc_fifo {
    NUM_OF_CHANNELS 4 DIN_ADDRESS_WIDTH 4 DIN_DATA_WIDTH 16 DOUT_DATA_WIDTH 16
}
add_ip analog.com:user:util_rfifo axi_ad9361_dac_fifo {
    DIN_DATA_WIDTH 16 DOUT_DATA_WIDTH 16 DIN_ADDRESS_WIDTH 4
}
connect axi_ad9361/l_clk axi_ad9361/clk util_ad9361_divclk/clk \
    util_ad9361_adc_fifo/din_clk axi_ad9361_dac_fifo/dout_clk
connect axi_ad9361/rst util_ad9361_adc_fifo/din_rst axi_ad9361_dac_fifo/dout_rst

set i 0
foreach rail {i0 q0 i1 q1} {
    connect axi_ad9361/adc_enable_$rail util_ad9361_adc_fifo/din_enable_$i
    connect axi_ad9361/adc_valid_$rail util_ad9361_adc_fifo/din_valid_$i
    connect axi_ad9361/adc_data_$rail util_ad9361_adc_fifo/din_data_$i
    connect axi_ad9361/dac_enable_$rail axi_ad9361_dac_fifo/dout_enable_$i
    connect axi_ad9361/dac_valid_$rail axi_ad9361_dac_fifo/dout_valid_$i
    connect axi_ad9361/dac_data_$rail axi_ad9361_dac_fifo/dout_data_$i
    incr i
}
connect util_ad9361_adc_fifo/din_ovf axi_ad9361/adc_dovf
connect axi_ad9361_dac_fifo/dout_unf axi_ad9361/dac_dunf

# IIO DMAs with the channel packers

add_ip analog.com:user:util_cpack2 util_ad9361_adc_pack {NUM_OF_CHANNELS 4 SAMPLE_DATA_WIDTH 16}
add_ip analog.com:user:util_upack2 util_ad9361_dac_upack {NUM_OF_CHANNELS 4 SAMPLE_DATA_WIDTH 16}
add_ip analog.com:user:axi_dmac axi_ad9361_adc_dma {
    DMA_TYPE_SRC 2 DMA_TYPE_DEST 0 CYCLIC 0 SYNC_TRANSFER_START 0 AXI_SLICE_SRC 0
    AXI_SLICE_DEST 0 DMA_2D_TRANSFER 0 DMA_DATA_WIDTH_SRC 64
}
add_ip analog.com:user:axi_dmac axi_ad9361_dac_dma {
    DMA_TYPE_SRC 0 DMA_TYPE_DEST 1 CYCLIC 1 AXI_SLICE_SRC 0 AXI_SLICE_DEST 0
    DMA_2D_TRANSFER 0 DMA_DATA_WIDTH_DEST 64
}
connect_intf axi_ad9361_dac_dma/m_axis util_ad9361_dac_upack/s_axis
connect util_ad9361_dac_upack/fifo_rd_underflow axi_ad9361_dac_fifo/din_unf
connect util_ad9361_adc_pack/fifo_wr_overflow util_ad9361_adc_fifo/dout_ovf

# Ethernet PHY

add_ip xilinx.com:ip:gmii_to_rgmii sys_rgmii {SupportLevel Include_Shared_Logic_in_Core}
connect sys_rstgen/peripheral_reset sys_rgmii/tx_reset sys_rgmii/rx_reset
connect sys_ps7/FCLK_CLK1 sys_rgmii/clkin
connect_intf sys_ps7/MDIO_ETHERNET_0 sys_rgmii/MDIO_GEM
connect_intf sys_rgmii/MDIO_PHY MDIO_PHY
connect_intf sys_rgmii/RGMII RGMII

# Reset of the GMII transmit domain. The receive domain has none: gmii_rx_clk stops without a
# link partner, and the core clears that side with its own start handshake.
add_ip xilinx.com:ip:proc_sys_reset sys_gmii_rstgen
connect sys_rstgen/peripheral_aresetn sys_gmii_rstgen/ext_reset_in

# pluto_direct

create_bd_cell -type module -reference pluto_direct pluto_direct

connect sys_rstgen/peripheral_reset pluto_direct/s_axi_lite_rst

connect util_ad9361_divclk/clk_out util_ad9361_divclk_reset/slowest_sync_clk \
    util_ad9361_adc_fifo/dout_clk axi_ad9361_dac_fifo/din_clk \
    util_ad9361_adc_pack/clk util_ad9361_dac_upack/clk \
    axi_ad9361_adc_dma/fifo_wr_clk axi_ad9361_dac_dma/m_axis_aclk pluto_direct/smp_clk
connect util_ad9361_divclk_reset/peripheral_reset \
    util_ad9361_adc_pack/reset util_ad9361_dac_upack/reset pluto_direct/smp_rst
connect util_ad9361_divclk_reset/peripheral_aresetn \
    util_ad9361_adc_fifo/dout_rstn axi_ad9361_dac_fifo/din_rstn

connect util_ad9361_adc_fifo/dout_valid_0 pluto_direct/adc_valid
connect pluto_direct/pack_valid util_ad9361_adc_pack/fifo_wr_en
connect axi_ad9361_dac_fifo/din_valid_0 pluto_direct/dac_req
connect pluto_direct/dac_rsp_valid axi_ad9361_dac_fifo/din_valid_in_0 \
    axi_ad9361_dac_fifo/din_valid_in_1 axi_ad9361_dac_fifo/din_valid_in_2 \
    axi_ad9361_dac_fifo/din_valid_in_3
connect pluto_direct/upack_rd_en util_ad9361_dac_upack/fifo_rd_en
connect util_ad9361_dac_upack/fifo_rd_valid pluto_direct/upack_rd_valid
for {set i 0} {$i < 4} {incr i} {
    connect util_ad9361_adc_fifo/dout_enable_$i pluto_direct/adc_enable_$i
    connect util_ad9361_adc_fifo/dout_data_$i pluto_direct/adc_data_$i
    connect pluto_direct/pack_enable_$i util_ad9361_adc_pack/enable_$i
    connect pluto_direct/pack_data_$i util_ad9361_adc_pack/fifo_wr_data_$i
    connect axi_ad9361_dac_fifo/din_enable_$i util_ad9361_dac_upack/enable_$i
    connect util_ad9361_dac_upack/fifo_rd_data_$i pluto_direct/upack_rd_data_$i
    connect pluto_direct/dac_rsp_data_$i axi_ad9361_dac_fifo/din_data_$i
}
connect_intf util_ad9361_adc_pack/packed_fifo_wr pluto_direct/s_fifo_wr
connect_intf pluto_direct/m_fifo_wr axi_ad9361_adc_dma/fifo_wr

connect sys_rgmii/gmii_tx_clk sys_ps7/ENET0_GMII_TX_CLK sys_gmii_rstgen/slowest_sync_clk \
    pluto_direct/gmii_tx_clk
connect sys_gmii_rstgen/peripheral_reset pluto_direct/gmii_tx_rst
connect sys_rgmii/gmii_rx_clk sys_ps7/ENET0_GMII_RX_CLK pluto_direct/gmii_rx_clk
connect sys_rgmii/speed_mode pluto_direct/speed_mode
connect sys_rgmii/gmii_col sys_ps7/ENET0_GMII_COL
connect sys_rgmii/gmii_crs sys_ps7/ENET0_GMII_CRS
foreach {signal ps7_pin} {txd TXD tx_en TX_EN tx_er TX_ER} {
    connect sys_ps7/ENET0_GMII_$ps7_pin pluto_direct/gem_$signal
    connect pluto_direct/phy_$signal sys_rgmii/gmii_$signal
}
foreach {signal ps7_pin} {rxd RXD rx_dv RX_DV rx_er RX_ER} {
    connect sys_rgmii/gmii_$signal pluto_direct/phy_$signal
    connect pluto_direct/gem_$signal sys_ps7/ENET0_GMII_$ps7_pin
}

# Registers: GP0

add_ip xilinx.com:ip:axi_interconnect axi_gp0_interconnect {NUM_SI 1 NUM_MI 4}
connect_intf sys_ps7/M_AXI_GP0 axi_gp0_interconnect/S00_AXI
set axi_clocks {sys_ps7/M_AXI_GP0_ACLK axi_gp0_interconnect/ACLK axi_gp0_interconnect/S00_ACLK}
set axi_resets {axi_gp0_interconnect/ARESETN axi_gp0_interconnect/S00_ARESETN}

set data_space [get_bd_addr_spaces sys_ps7/Data]
set i 0
foreach {cell intf address range} {
    axi_ad9361          s_axi       0x79020000 64K
    axi_ad9361_adc_dma  s_axi       0x7C400000 4K
    axi_ad9361_dac_dma  s_axi       0x7C420000 4K
    pluto_direct        s_axi_lite  0x43C20000 4K
} {
    set mi axi_gp0_interconnect/M0$i
    connect_intf ${mi}_AXI $cell/$intf
    lappend axi_clocks ${mi}_ACLK
    lappend axi_resets ${mi}_ARESETN
    if {$cell eq "pluto_direct"} {
        lappend axi_clocks pluto_direct/s_axi_lite_clk
    } else {
        lappend axi_clocks $cell/s_axi_aclk
        lappend axi_resets $cell/s_axi_aresetn
    }
    assign_bd_address -offset $address -range $range -target_address_space $data_space \
        [get_bd_addr_segs -of_objects [get_bd_intf_pins $cell/$intf]]
    incr i
}

# DMA memory access: HP1 and HP2, 1 GiB of DDR. A wrong range gives all-zero samples.

foreach {cell intf port} {
    axi_ad9361_adc_dma m_dest_axi HP1
    axi_ad9361_dac_dma m_src_axi  HP2
} {
    connect_intf $cell/$intf sys_ps7/S_AXI_$port
    lappend axi_clocks $cell/${intf}_aclk sys_ps7/S_AXI_${port}_ACLK
    lappend axi_resets $cell/${intf}_aresetn
    assign_bd_address -offset 0x00000000 -range 1G \
        -target_address_space [get_bd_addr_spaces $cell/$intf] \
        [get_bd_addr_segs sys_ps7/S_AXI_$port/${port}_DDR_LOWOCM]
}

foreach pin $axi_clocks {
    connect sys_ps7/FCLK_CLK0 $pin
}
foreach pin $axi_resets {
    connect sys_rstgen/peripheral_aresetn $pin
}

# Interrupts: inputs 13 and 12 are SPI 57 and 56 of the device tree

add_ip xilinx.com:ip:xlconcat sys_concat_intc {NUM_PORTS 16}
for {set i 0} {$i < 16} {incr i} {
    switch $i {
        13      { connect axi_ad9361_adc_dma/irq sys_concat_intc/In13 }
        12      { connect axi_ad9361_dac_dma/irq sys_concat_intc/In12 }
        default { connect const_0/dout sys_concat_intc/In$i }
    }
}
connect sys_concat_intc/dout sys_ps7/IRQ_F2P
