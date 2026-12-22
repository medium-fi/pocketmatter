# All pin delays use the same 74.25 MHz input reference, including the
# divided SDR clock output. Constrain clock tCO to 2.000..10.768 ns.
set_output_delay -clock clk_74a -max 2.70 [get_ports dram_clk]
set_output_delay -clock clk_74a -min -2.00 [get_ports dram_clk]
# Commands, OE and DQ launch on opposite cycles to rising SDRAM CLK.
# Bound their tCO to 0..12.668 ns. Worst setup and hold are each
# 13.468 - 10.768 = 2.700 ns before board skew (device needs 2/1 ns).
set ramout [get_ports {dram_a[*] dram_ba[*] dram_dq[*] dram_dqm[*] dram_we_n dram_ras_n dram_cas_n dram_cke}]
set_output_delay -clock clk_74a -max 0.80 $ramout
set_output_delay -clock clk_74a -min 0.00 $ramout
# External read path from the same reference: 10.768 ns worst outbound
# clock + 5.5 ns CL3 tAC + 1.2 ns round trip. Earliest change tOH=2.5.
set_input_delay -clock clk_74a -max 17.50 [get_ports {dram_dq[*]}]
set_input_delay -clock clk_74a -min 2.50 [get_ports {dram_dq[*]}]
# din only feeds the register enabled on rising SDRAM cycles (every
# second core edge). Capture the previous word with same-edge hold.
set_multicycle_path -from [get_ports {dram_dq[*]}] -setup -end 2
set_multicycle_path -from [get_ports {dram_dq[*]}] -hold -end 1
