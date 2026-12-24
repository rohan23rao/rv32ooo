# Holds the scheduler loop and the operand path together: issue queue,
# register file and execution units side by side in the middle of the core.
# Everything else is placed freely around them.
#
#   +---------------------------+
#   |                           |
#   |  issue | regfile | execute|
#   |                           |
#   +---------------------------+

set util   0.60
set height 0.50
set order  {issue regfile execute}
# channel between two regions, for buffers that belong to neither
set gap    2.16

set block [ord::get_db_block]
set dbu   [$block getDbUnitsPerMicron]
set core  [$block getCoreArea]
set H     [expr {([$core yMax] - [$core yMin]) / double($dbu)}]
set W     [expr {([$core xMax] - [$core xMin]) / double($dbu)}]
set h     [expr {$H * $height}]

set gone 0
set f [open $::env(PNR_BLOCKS)]
while {[gets $f line] >= 0} {
  lassign $line blk area
  set name [string map {\[ \\\[ \] \\\]} [lindex [split $line " "] 2]]
  set inst [$block findInst $name]
  if {$inst eq "NULL"} { set inst [$block findInst [lindex [split $line " "] 2]] }
  # the flow has already removed some buffers
  if {$inst eq "NULL"} { incr gone; continue }
  lappend insts($blk) $inst
  set a($blk) [expr {[info exists a($blk)] ? $a($blk) + $area : $area}]
}
close $f
puts "regions: $gone cells of the netlist are gone"
if {$gone > 5000} { error "regions: instance names do not match" }

set total 0
foreach b $order { set total [expr {$total + $a($b)}] }
set x  [expr {[$core xMin] / double($dbu) + ($W - $total / ($util * $h) - 2 * $gap) / 2}]
set y0 [expr {[$core yMin] / double($dbu) + ($H - $h) / 2}]
foreach b $order {
  set w [expr {$a($b) / ($util * $h)}]
  # whole rows and sites
  set x0 [expr {round($x / 0.054) * 0.054}]
  set x1 [expr {round(($x + $w) / 0.054) * 0.054}]
  set ya [expr {round($y0 / 0.27) * 0.27}]
  set yb [expr {round(($y0 + $h) / 0.27) * 0.27}]
  puts [format "region %-8s %6d cells  %7.1f um2  %.1f %.1f %.1f %.1f" $b \
    [llength $insts($b)] $a($b) $x0 $ya $x1 $yb]
  set r [odb::dbRegion_create $block "r_$b"]
  odb::dbBox_create $r [expr {int($x0 * $dbu)}] [expr {int($ya * $dbu)}] \
    [expr {int($x1 * $dbu)}] [expr {int($yb * $dbu)}]
  set g [odb::dbGroup_create $r "g_$b"]
  foreach i $insts($b) { $g addInst $i }
  set x [expr {$x + $w + $gap}]
}
