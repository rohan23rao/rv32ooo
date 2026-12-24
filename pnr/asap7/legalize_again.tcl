# The optimizer after detailed placement moves cells that belong to no region
# up against a region's edge, one database unit off the site grid. Legalize
# once more, so that both floorplans keep the optimizer.
rename improve_placement improve_placement_once
proc improve_placement {args} {
  improve_placement_once {*}$args
  detailed_placement
}
