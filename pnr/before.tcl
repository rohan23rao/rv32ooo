# The same netlist before layout: ideal clock, no wires, register to register.
# Environment: PNR_LIB, PNR_NET, PNR_TOP, PNR_PERIOD_PS, PNR_FROM, PNR_TO (cells).
read_liberty $env(PNR_LIB)
read_verilog $env(PNR_NET)
link_design $env(PNR_TOP)
create_clock -name clk -period $env(PNR_PERIOD_PS) [get_ports clk]
set_clock_uncertainty -setup [expr {$env(PNR_PERIOD_PS) * 0.05 + 5}] [get_clocks clk]
proc show {tag pe} {
  set n 0
  foreach p [get_property $pe points] { incr n }
  puts "$tag [get_property $pe slack] [get_full_name [get_property $pe startpoint]] [get_full_name [get_property $pe endpoint]] $n"
}
foreach pe [find_timing_paths -from [all_registers -clock_pins] -to [all_registers -data_pins]] { show WORST $pe }
foreach pe [find_timing_paths -from [get_cells $env(PNR_FROM)] -to [get_cells $env(PNR_TO)]] { show SAME $pe }
exit
