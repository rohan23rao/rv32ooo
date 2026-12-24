# ooo_core on ASAP7 with OpenROAD-flow-scripts. The netlist is the one syn/
# reports on, so synthesis and layout start from the same gates.
export PLATFORM        = asap7
export DESIGN_NAME     = $(PNR_TOP)
export DESIGN_NICKNAME = rv32_ooo

# typical, 0.70 V and 25 C, like synthesis; the platform default is fast
export CORNER = TC

export VERILOG_FILES       =
export SYNTH_NETLIST_FILES = $(PNR_NETLIST)
export SDC_FILE            = $(PNR_DIR)/constraint.sdc

# same outline for every floorplan
export CORE_UTILIZATION       = 45
export CORE_ASPECT_RATIO      = 1
export CORE_MARGIN            = 2
export PLACE_DENSITY_LB_ADDON = 0.10

export TNS_END_PERCENT = 20
export GPL_TIMING_DRIVEN = 1
export GPL_ROUTABILITY_DRIVEN = 1
export SKIP_GATE_CLONING = 1

# default: the tool places everything on its own
# blocks:  regions.tcl holds chosen blocks in regions, see docs/layout.md
ifneq ($(PNR_REGIONS),)
export POST_FLOORPLAN_TCL = $(PNR_DIR)/regions.tcl
export PRE_DETAIL_PLACE_TCL = $(PNR_DIR)/legalize_again.tcl
endif

# v1 was laid out without this, see docs/layout.md
ifneq ($(PNR_IO_LATENCY_PS),)
export PRE_CTS_TCL = $(PNR_DIR)/ports_after_cts.tcl
endif
