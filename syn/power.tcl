# Average power of a mapped netlist from recorded switching activity.
# Environment: STA_LIB, STA_BB_LIB, STA_NETLIST, STA_TOP, STA_PERIOD_NS, STA_SAIF, STA_SCOPE.
# STA_REGS gets the power of every register.
read_liberty $env(STA_LIB)
set_cmd_units -time ns -capacitance pf -resistance kohm -voltage v -power mW
if {[info exists env(STA_BB_LIB)]} { read_liberty $env(STA_BB_LIB) }
read_verilog $env(STA_NETLIST)
link_design $env(STA_TOP)
if {[info exists env(STA_SPEF)]} { read_spef $env(STA_SPEF) }
create_clock -name clk -period $env(STA_PERIOD_NS) [get_ports clk]
if {[info exists env(STA_SPEF)]} { set_propagated_clock [get_clocks clk] }
read_saif -scope $env(STA_SCOPE) $env(STA_SAIF)
puts "==== annotation ===="
report_activity_annotation
puts "==== power ===="
report_power -digits 6
report_power -instances [all_registers -cells] -format json > $env(STA_REGS)
exit
