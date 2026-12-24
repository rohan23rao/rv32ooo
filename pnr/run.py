#!/usr/bin/env python3
"""Place and route ooo_core with OpenROAD-flow-scripts on ASAP7.

  run.py --name v1_default --netlist ../syn/out/ooo_core.asap7.tt/best/netlist.v --period 1550
  run.py --name v1_blocks  ... --regions blocks

Everything goes to pnr/out/NAME, which is not in git. collect.py makes the
numbers under results/ from it. ORFS lives in /opt/orfs and runs through
/opt/orfs_run, see docs/layout.md.
"""
import argparse
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FLOW = "/OpenROAD-flow-scripts/flow"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--netlist", required=True)
    ap.add_argument("--period", type=int, required=True, help="ps")
    ap.add_argument("--top", default="ooo_core")
    ap.add_argument("--regions", default="", help="a set from asap7/regions.tcl")
    ap.add_argument("--io-latency", default="", help="ps, clock delay of what is behind the ports")
    ap.add_argument("--cores", type=int, default=2)
    ap.add_argument("targets", nargs="*", default=["floorplan", "place", "cts", "route", "do-finish"])
    a = ap.parse_args()
    out = os.path.join(HERE, "out", a.name)
    os.makedirs(out, exist_ok=True)
    if "floorplan" in a.targets:      # nothing of an earlier run may be left
        for d in ("results", "logs", "reports", "objects", "report"):
            shutil.rmtree(os.path.join(out, d), ignore_errors=True)
    # constants need tie cells, one per pin so that none has a long wire
    net = os.path.join(out, "netlist.v")
    subprocess.run(["yosys", "-q", "-p", f"read_verilog {a.netlist}; "
                    "hilomap -hicell TIEHIx1_ASAP7_75t_R H -locell TIELOx1_ASAP7_75t_R L; "
                    f"clean; write_verilog -noattr -noexpr {net}"], check=True)
    subprocess.run([sys.executable, os.path.join(HERE, "blocks.py"), net,
                    os.path.join(out, "blocks.txt")], check=True)
    env = [f"PNR_TOP={a.top}", f"PNR_BLOCKS={out}/blocks.txt", f"PNR_NETLIST={net}", f"PNR_DIR={HERE}/asap7", f"PNR_PERIOD_PS={a.period}",
           f"PNR_REGIONS={a.regions}", f"PNR_IO_LATENCY_PS={a.io_latency}", f"WORK_HOME={out}", f"NUM_CORES={a.cores}",
           "FLOW_VARIANT=base"]
    for t in a.targets:
        with open(os.path.join(out, f"{t}.log"), "w") as log:
            r = subprocess.run(["/opt/orfs_run", "env", *env, "make", "-C", FLOW,
                                f"DESIGN_CONFIG={HERE}/asap7/config.mk", t],
                               stdout=log, stderr=subprocess.STDOUT)
        print(f"{a.name}: {t} {'done' if r.returncode == 0 else 'FAILED, see ' + log.name}", flush=True)
        if r.returncode:
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
