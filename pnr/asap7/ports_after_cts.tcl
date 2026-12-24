# From here on the clock tree is real and a launching flop sees its delay. The
# caches behind the ports would hang on the same tree, so the ports get the
# same delay. Without this every output looks late by one tree.
# The uncertainty stood in for the skew, which is now real too.
set latency $::env(PNR_IO_LATENCY_PS)
set_input_delay  [expr {250 + $latency}] -clock clk [all_inputs -no_clocks]
set_output_delay [expr {100 - $latency}] -clock clk [all_outputs]
set_clock_uncertainty -setup [expr {$::env(PNR_PERIOD_PS) * 0.05 + 5}] [get_clocks clk]
set_clock_uncertainty -hold 10 [get_clocks clk]
