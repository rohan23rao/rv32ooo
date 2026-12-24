#!/usr/bin/env python3
"""Power of the mapped core with recorded activity.

Each program runs on the RTL with the pins of ooo_top recorded. The mapped
netlist is simulated with the same inputs and has to give the same outputs in
every cycle. Over the measured region the simulator counts how often every net
switches, which OpenSTA turns into power at the period the netlist meets.

What is missing: glitches (cells switch without delay), the clock tree and
wires (before layout), and the cache arrays (black boxes, no power model).

Usage: power.py [--netlist syn/out/ooo_top.asap7.tt/best] [--out FILE]
                [--period NS] [--programs dhrystone,matmul,...]
"""
import argparse
import json
import os
import re
import subprocess
import sys

from bench import BENCH, COMMON, FLAGS
from gate_table import Netlist
from simlib import BUILD, ROOT, compile_elf, pmap, run

sys.path.insert(0, os.path.join(ROOT, "pnr"))
import blocks as cell_block  # noqa: E402

LIB = "/opt/pdk/asap7/merged/asap7_rvt_tt.lib"


def sh(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode:
        raise SystemExit(" ".join(map(str, cmd)) + "\n" + (r.stdout + r.stderr)[-3000:])
    return r.stdout


def build_sim(work):
    exe = os.path.join(work, "gate_sim")
    sh(["g++", "-O3", "-march=native", "-o", exe, os.path.join(ROOT, "tb/harness/gate_sim.cpp")])
    return exe


def cell_blocks(path):
    """{instance: (block, kind)}; pnr/blocks.py says which block a gate is in."""
    cells = cell_block.read(path)
    kind = {"DFF": "flops", "ICG": "clock_gates"}
    return {c[1]: (b, kind.get(c[0][:3], "gates")) for c, b in zip(cells, cell_block.assign(cells))}


def program_power(name, sim, net, blocks, netdir, period, work):
    # fewer passes than the performance runs, the loops are the same
    short = [f if not f.startswith("-DITERATIONS") else "-DITERATIONS=1" for f in BENCH[name][1]]
    elf = compile_elf(os.path.join(work, name + ".elf"), COMMON + BENCH[name][0], FLAGS + short)
    pins, st = os.path.join(work, name + ".pins"), os.path.join(work, name + ".json")
    ok, txt = run("default", elf, record=pins, stats=st, lat=20)
    if not ok:
        raise SystemExit(txt)
    s = json.load(open(st))
    counts, saif = os.path.join(work, name + ".cnt"), os.path.join(work, name + ".saif")
    msg = sh([sim, os.path.join(work, "table"), pins, str(s["roi_start"]), str(s["roi_end"]), counts]).strip()
    os.remove(pins)
    cycles, enabled = net.saif(counts, saif, period)
    env = dict(os.environ, STA_LIB=LIB, STA_NETLIST=os.path.join(netdir, "netlist.v"),
               STA_TOP="ooo_top", STA_PERIOD_NS=str(period), STA_SAIF=saif,
               STA_SCOPE="ooo_top", STA_CELLS=os.path.join(work, name + ".cells.json"))
    bb = os.path.join(netdir, "blackboxes.lib")
    if os.path.exists(bb):
        env["STA_BB_LIB"] = bb
    rpt = sh(["sta", "-no_init", "-no_splash", "-exit", os.path.join(ROOT, "syn/power.tcl")], env=env)
    open(os.path.join(work, name + ".rpt"), "w").write(rpt)
    ipc = s["instructions"] / s["cycles"]
    res = {"replay": msg, "cycles": cycles, "ipc": round(ipc, 4), "groups_mw": {},
           "blocks_mw": {}}
    m = re.search(r"^saif\s+(\d+)", rpt, re.M)
    un = re.search(r"^unannotated\s+(\d+)", rpt, re.M)
    if m and un:
        res["annotated_percent"] = round(100 * int(m.group(1)) / (int(m.group(1)) + int(un.group(1))), 2)
    for g, i, sw, lk, tot in re.findall(
            r"^(Sequential|Combinational|Clock|Macro|Pad|Total)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)", rpt, re.M):
        res["groups_mw"][g.lower()] = {k: round(1e3 * float(x), 5) for k, x in
                                       zip(("internal", "switching", "leakage", "total"),
                                           (i, sw, lk, tot))}
    for r in json.loads(open(env["STA_CELLS"]).read().replace("\\", "")):
        if r["name"] not in blocks and r["total"] == 0:
            continue                        # a cache array
        blk, kind = blocks[r["name"]]
        x = res["blocks_mw"].setdefault(blk, {"flops": 0.0, "clock_gates": 0.0, "gates": 0.0})
        x[kind] += 1e3 * r["total"]
    for x in res["blocks_mw"].values():
        for k in x:
            x[k] = round(x[k], 4)
    p = res["groups_mw"]["total"]["total"]
    res["power_mw"] = round(p, 3)
    res["energy_per_instruction_pj"] = round(p * period / ipc, 3)
    return name, res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--netlist", default=os.path.join(ROOT, "syn/out/ooo_top.asap7.tt/best"))
    ap.add_argument("--period", type=float, help="ns; default: what the netlist meets")
    ap.add_argument("--programs", default="dhrystone,coremark,matmul,branchy")
    ap.add_argument("--out")
    a = ap.parse_args()
    if not a.period:
        s = json.load(open(os.path.join(a.netlist, "..", "summary.json")))
        a.period = s["min_period_ns"]
    work = os.path.join(BUILD, "power")
    os.makedirs(work, exist_ok=True)
    sim = build_sim(work)
    net = Netlist(os.path.join(a.netlist, "netlist.v"), LIB, work)
    net.write(os.path.join(work, "table"))
    blocks = cell_blocks(os.path.join(a.netlist, "netlist.v"))
    out = {"corner": "asap7 tt, 0.70 V, 25 C", "period_ns": a.period, "programs": {}}
    for name, r in pmap(lambda n: program_power(n, sim, net, blocks, a.netlist, a.period, work),
                        a.programs.split(",")):
        out["programs"][name] = r
        print(f"{name:<10} {r['power_mw']:>8.2f} mW  {r['energy_per_instruction_pj']:>6.2f} pJ per "
              f"instruction, {r.get('annotated_percent')}% of nets annotated, {r['replay']}")
    if a.out:
        os.makedirs(os.path.dirname(a.out), exist_ok=True)
        json.dump(out, open(a.out, "w"), indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
