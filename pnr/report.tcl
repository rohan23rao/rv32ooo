# Reads a finished layout and writes what collect.py needs. Runs in OpenROAD.
# Environment: PNR_ODB, PNR_SDC, PNR_SPEF (or none: estimated wires), PNR_OUT,
# PNR_LIBS, PNR_RC.
foreach l $env(PNR_LIBS) { read_liberty $l }
read_db $env(PNR_ODB)
read_sdc $env(PNR_SDC)
set_propagated_clock [all_clocks]
if {$env(PNR_SPEF) ne ""} {
  read_spef $env(PNR_SPEF)
} else {
  source $env(PNR_RC)
  estimate_parasitics -placement
}
set block [ord::get_db_block]
set dbu [$block getDbUnitsPerMicron]

write_verilog $env(PNR_OUT)/design.v

# every placed cell: name, master, x, y, width, height in um
set f [open $env(PNR_OUT)/cells.txt w]
foreach i [$block getInsts] {
  set b [$i getBBox]
  puts $f [format "%s %s %.3f %.3f %.3f %.3f" [$i getName] [[$i getMaster] getName] \
    [expr {[$b xMin] / double($dbu)}] [expr {[$b yMin] / double($dbu)}] \
    [expr {([$b xMax] - [$b xMin]) / double($dbu)}] [expr {([$b yMax] - [$b yMin]) / double($dbu)}]]
}
close $f
set f [open $env(PNR_OUT)/outline.txt w]
foreach a [list [$block getDieArea] [$block getCoreArea]] {
  puts $f "[expr {[$a xMin] / double($dbu)}] [expr {[$a yMin] / double($dbu)}] [expr {[$a xMax] / double($dbu)}] [expr {[$a yMax] / double($dbu)}]"
}
close $f

# every signal net: routed length, or half perimeter if there is no wire yet
set routed [expr {$env(PNR_SPEF) ne ""}]
if {$routed} { report_wire_length -net * -detailed_route -file $env(PNR_OUT)/wires.csv }
set f [open $env(PNR_OUT)/nets.txt w]
foreach n [$block getNets] {
  if {[$n getSigType] in {POWER GROUND}} { continue }
  set b [$n getTermBBox]
  set l [expr {[$b xMax] - [$b xMin] + [$b yMax] - [$b yMin]}]
  set d [$n getFirstOutput]
  puts $f "[$n getName] [$n getSigType] [expr {$l / double($dbu)}] [expr {$d eq "NULL" ? "-" : [[$d getInst] getName]}]"
}
close $f

# the worst path into each block, the 20 worst
# between registers and the worst hold path
proc path {pe f tag} {
  puts $f "PATH $tag [get_property $pe slack] [get_full_name [get_property $pe startpoint]] [get_full_name [get_property $pe endpoint]]"
  foreach p [get_property $pe points] {
    puts $f "POINT [get_full_name [get_property $p pin]] [get_property $p arrival]"
  }
}
set f [open $env(PNR_OUT)/paths.txt w]
foreach b {u_frontend. u_rename. u_iq. u_exec.u_rf. u_exec. u_lsu. u_rob. u_csr.} {
  set ff {}
  foreach c [all_registers -cells] {
    if {[string match "$b*" [get_full_name $c]]} { lappend ff $c }
  }
  foreach pe [find_timing_paths -to $ff -path_delay max] { path $pe $f $b }
}
set outs [all_outputs]
# register to register: the caches' side of the clock tree is not known here
foreach pe [find_timing_paths -to [all_registers -data_pins] -from [all_registers -clock_pins] \
              -path_delay max -group_path_count 20 -unique_paths_to_endpoint] { path $pe $f reg }
foreach pe [find_timing_paths -to [all_registers -data_pins] -from [all_registers -clock_pins] \
              -path_delay min] { path $pe $f hold }
foreach pe [find_timing_paths -to $outs -path_delay max] { path $pe $f outputs }
close $f

report_worst_slack -max -digits 2
report_worst_slack -min -digits 2
report_tns -digits 2
report_clock_skew
report_checks -path_delay max -fields {net slew capacitance fanout} -digits 2
exit
