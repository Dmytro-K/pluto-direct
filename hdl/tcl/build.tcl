# SPDX-License-Identifier: BSD-2-Clause
# Builds the bitstream: project, block design, synthesis, implementation, checks, reports, XSA.
#
#   vivado -mode batch -source build.tcl -tclargs \
#       <output dir> <ADI library> <IP cache> <jobs> <RTL files>
#
# Writes <output dir>/pluto_direct.xsa (only when every check passes) and <output dir>/reports/.
# The project stays in <output dir>/vivado/pluto_direct.xpr for a look in the GUI.

set rtl_files [lassign $argv out_dir adi_library ip_cache jobs]
set out_dir [file normalize $out_dir]
set tcl_dir [file dirname [file normalize [info script]]]
set constr_dir [file normalize $tcl_dir/../constr]
set report_dir $out_dir/reports
set xsa $out_dir/pluto_direct.xsa

file delete -force $report_dir $xsa
file mkdir $report_dir $ip_cache

proc run_and_check {run args} {
    launch_runs $run {*}$args
    wait_on_run $run
    if {[get_property PROGRESS [get_runs $run]] ne "100%"} {
        error "run $run failed: [get_property STATUS [get_runs $run]]"
    }
}

# Project

create_project pluto_direct $out_dir/vivado -part xc7z020clg484-2 -force
config_ip_cache -import_from_project -use_cache_location $ip_cache
set_property ip_repo_paths [file normalize $adi_library] [current_project]
update_ip_catalog

# All resets between clock domains of this design end in proc_sys_reset or a synchroniser
set_msg_config -id {BD 41-1343} -new_severity WARNING
# A parameter that does not exist or is read-only must not be skipped silently
set_msg_config -id {BD 41-1276} -new_severity ERROR

add_files -norecurse $rtl_files
add_files -fileset constrs_1 -norecurse \
    [list $constr_dir/system_constr.xdc $constr_dir/pluto_direct_cdc.xdc]
# The CDC rules need the clocks that the IP constraints create, and neither file means anything
# to the out-of-context synthesis of the block design.
set_property PROCESSING_ORDER LATE [get_files $constr_dir/pluto_direct_cdc.xdc]
set_property USED_IN_SYNTHESIS false [get_files $constr_dir/pluto_direct_cdc.xdc]
update_compile_order -fileset sources_1

# Block design

create_bd_design system
source $tcl_dir/system_bd.tcl
regenerate_bd_layout
validate_bd_design
save_bd_design

set bd_file [get_files system.bd]
set_property synth_checkpoint_mode Hierarchical $bd_file
generate_target {synthesis implementation} $bd_file
create_ip_run $bd_file
add_files -norecurse [make_wrapper -files $bd_file -top]
set_property top system_top [current_fileset]
update_compile_order -fileset sources_1

# Synthesis

run_and_check synth_1 -jobs $jobs

# Implementation

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.TCL.PRE $tcl_dir/hold_fix.tcl [get_runs impl_1]
run_and_check impl_1 -to_step write_bitstream -jobs $jobs

# Reports and checks

open_run impl_1
report_timing_summary -max_paths 10 -file $report_dir/timing_summary.rpt
report_utilization -file $report_dir/utilization.rpt
report_utilization -hierarchical -file $report_dir/utilization_hierarchical.rpt
report_cdc -details -file $report_dir/cdc.rpt
report_exceptions -file $report_dir/exceptions.rpt
report_methodology -file $report_dir/methodology.rpt
report_route_status -file $report_dir/route_status.rpt
report_clock_interaction -file $report_dir/clock_interaction.rpt
check_timing -file $report_dir/check_timing.rpt

set wns [get_property SLACK [get_timing_paths -setup]]
set whs [get_property SLACK [get_timing_paths -hold]]
set tpws [get_property STATS.TPWS [get_runs impl_1]]
set unrouted [llength [get_nets -quiet -hierarchical -top_net_of_hierarchical_group -filter \
    {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS}]]
set summary "WNS $wns ns, WHS $whs ns, TPWS $tpws ns, $unrouted nets with routing errors"

set failures {}
foreach {name value} [list WNS $wns WHS $whs TPWS $tpws] {
    if {![string is double -strict $value]} {
        lappend failures "$name is unknown"
    } elseif {$value < 0} {
        lappend failures "$name is negative"
    }
}
if {$unrouted != 0} {
    lappend failures "the design is not fully routed"
}

# Every crossing between the clocks of pluto_direct has a datapath-only or false path rule, which
# also removes its hold check. A hold path between two of them is a crossing made without pd_sync,
# pd_bus_cdc or pd_afifo; the router would even detour it, and ruin good paths, to fix its hold.
set core i_system_wrapper/system_i/pluto_direct
set core_clocks {s_axi_lite_clk smp_clk gmii_tx_clk gmii_rx_clk}
foreach from $core_clocks {
    foreach to $core_clocks {
        if {$from eq $to} {
            continue
        }
        set path [get_timing_paths -quiet -hold \
            -from [get_clocks -of_objects [get_pins $core/$from]] \
            -to [get_clocks -of_objects [get_pins $core/$to]]]
        # A path that an exception removes from hold analysis is returned without a slack
        if {$path ne "" && [string is double -strict [get_property SLACK $path]]} {
            set start [get_property STARTPOINT_PIN $path]
            set end [get_property ENDPOINT_PIN $path]
            lappend failures "unsafe crossing $from -> $to: $start -> $end"
        }
    }
}

if {$failures ne {}} {
    error "pluto-direct: [join $failures {, }] ($summary). See $report_dir"
}

# The bitstream inside is named after the file, and the firmware scripts look for system_top.bit
write_hw_platform -fixed -include_bit -force -file $out_dir/vivado/system_top.xsa
file rename -force $out_dir/vivado/system_top.xsa $xsa
puts "INFO: pluto-direct: $summary"
