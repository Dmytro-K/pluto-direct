# SPDX-License-Identifier: BSD-2-Clause
# Clock domain crossings of the pluto_direct core. They are made only by pd_sync (and
# pd_pulse_sync, which is built on it), pd_bus_cdc and pd_afifo, so the rules select cells by the
# register names of those modules inside system_i/pluto_direct.
#
# Domains: s_axi_lite_clk 100 MHz, smp_clk <= 61.44 MHz, gmii_tx_clk and gmii_rx_clk 125 MHz.
# The shortest period is 8 ns. Read this file after the IP constraints, which create the clocks
# (PROCESSING_ORDER LATE).

# 1. First stage of every synchroniser, including the Gray pointers of pd_afifo. The limit is
#    below the shortest source period, so two successive Gray codes can not be mixed: the skew
#    between the bits of one pointer stays under one source clock.
set_max_delay -datapath_only \
    -from [get_cells -hier -filter {NAME =~ *system_i/pluto_direct/* && IS_SEQUENTIAL}] \
    -to [get_cells -hier -filter {NAME =~ *system_i/pluto_direct/*sync_meta_reg*}] 7.000

# 2. speed_mode comes from gmii_to_rgmii and is quasi-static.
set_false_path -through [get_pins -hier -filter {NAME =~ *system_i/pluto_direct/speed_mode*}]

# 3. pd_bus_cdc: cdc_hold is stable from the request toggle until the acknowledge returns, and
#    the destination copies it at least two of its clocks after the toggle was launched.
set_max_delay -datapath_only \
    -from [get_cells -hier -filter {NAME =~ *system_i/pluto_direct/*cdc_hold_reg* && IS_SEQUENTIAL}] \
    8.000

# 4. pd_afifo in distributed RAM: the RAM is written on w_clk and read through r_ram on r_clk. A
#    word is read only after its Gray pointer passed rule 1, at least two read clocks after the
#    write. Block RAM has no such path, hence -quiet for a design without distributed FIFOs.
set_max_delay -quiet -datapath_only \
    -from [get_cells -quiet -hier \
        -filter {NAME =~ *system_i/pluto_direct/*/mem_reg* && REF_NAME !~ RAMB*}] \
    -to [get_cells -quiet -hier -filter {NAME =~ *system_i/pluto_direct/*/r_ram_reg*}] 8.000
