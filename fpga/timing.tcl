# Report every SDRAM lane at the slow setup and fast hold corners.
project_open ap_core
foreach {model check} {slow setup fast hold} {
    create_timing_netlist -model $model
    read_sdc
    update_timing_netlist
    report_timing -$check -npaths 8 -detail full_path -file output_files/core_$check.rpt
    report_timing -$check -from [get_ports {dram_dq[*]}] -npaths 128 -nworst 1 \
        -detail full_path -file output_files/mem_in_$check.rpt
    report_timing -$check -to [get_ports {dram_*}] -npaths 128 -nworst 2 \
        -detail full_path -file output_files/mem_out_$check.rpt
    delete_timing_netlist
}
project_close
