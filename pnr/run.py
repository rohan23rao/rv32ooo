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
    ap.add_argument("--regions", default="", help="a set from asap7/regions.tcl")
    ap.add_argument("--cores", type=int, default=2)
    ap.add_argument("targets", nargs="*", default=["floorplan", "place", "cts", "route", "do-finish"])
    a = ap.parse_args()
    out = os.path.join(HERE, "out", a.name)
    os.makedirs(out, exist_ok=True)
    net = os.path.join(out, "netlist.v")
    if not os.path.exists(net) or open(net).read() != open(a.netlist).read():
        shutil.copy(a.netlist, net)
    env = [f"PNR_NETLIST={net}", f"PNR_DIR={HERE}/asap7", f"PNR_PERIOD_PS={a.period}",
           f"PNR_REGIONS={a.regions}", f"WORK_HOME={out}", f"NUM_CORES={a.cores}",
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
