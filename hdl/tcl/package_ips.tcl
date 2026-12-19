# SPDX-License-Identifier: BSD-2-Clause
# Packages the ADI IP cores of the block design from a copy of the needed parts of adi-hdl, so
# that the submodule stays clean.
#
#   vivado -mode batch -source package_ips.tcl -tclargs <adi-hdl> <copy>
#
# <copy>/library becomes the IP repository of build.tcl. The Makefile runs this script only when
# a source of these cores has changed, so it always starts from a fresh copy.

lassign $argv pd_src pd_dst
set pd_src [file normalize $pd_src]
set pd_dst [file normalize $pd_dst]

# Keep in step with ADI_PARTS in the Makefile.
set pd_parts {
    scripts
    projects/scripts
    library/scripts
    library/common
    library/interfaces
    library/xilinx/common
    library/xilinx/util_clkdiv
    library/util_cdc
    library/util_axis_fifo
    library/axi_dmac
    library/axi_ad9361
    library/util_wfifo
    library/util_rfifo
    library/util_pack
}

# In dependency order: axi_dmac uses the framelock interface, util_axis_fifo and util_cdc.
set pd_jobs {
    library/axi_dmac/interfaces     interfaces_ip.tcl
    library/util_cdc                util_cdc_ip.tcl
    library/util_axis_fifo          util_axis_fifo_ip.tcl
    library/axi_dmac                axi_dmac_ip.tcl
    library/xilinx/util_clkdiv      util_clkdiv_ip.tcl
    library/axi_ad9361              axi_ad9361_ip.tcl
    library/util_wfifo              util_wfifo_ip.tcl
    library/util_rfifo              util_rfifo_ip.tcl
    library/util_pack/util_cpack2   util_cpack2_ip.tcl
    library/util_pack/util_upack2   util_upack2_ip.tcl
}

file delete -force $pd_dst
foreach pd_part $pd_parts {
    file mkdir [file dirname $pd_dst/$pd_part]
    file copy $pd_src/$pd_part $pd_dst/$pd_part
}

# The ADI scripts are written for 2023.2
set ::env(ADI_IGNORE_VERSION_CHECK) 1

foreach {pd_dir pd_script} $pd_jobs {
    puts "INFO: pluto-direct: packaging $pd_dir"
    cd $pd_dst/$pd_dir
    source $pd_script
    if {[current_project -quiet] ne ""} {
        close_project
    }
}
