# ps. The caches are outside: a request leaves within the cycle and the SRAM
# answers in the next one, so both sides get what the full synthesis run shows.
set period $::env(PNR_PERIOD_PS)
create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty [expr {$period * 0.05 + 5}] [get_clocks clk]
set in  [all_inputs -no_clocks]
set_input_delay  250 -clock clk $in
set_output_delay 100 -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
