#!/usr/bin/env python3
"""Numbers and pictures of a finished layout.

  collect.py --name v1_default --out ../results/v1/layout_default.json
             [--stage 6_final] [--img ../docs/img/layout_v1_default.png]

Reads the flow's own reports and what report.tcl writes: placement, wire
lengths and the worst paths, each split into gates and wires.
"""
import argparse
import collections
import glob
import json
import os
import re
import shutil
import subprocess

import blocks

HERE = os.path.dirname(os.path.abspath(__file__))
ORFS = "/OpenROAD-flow-scripts"
COLORS = {"issue": "#f47230", "regfile": "#257de0", "execute": "#00b894", "rename": "#f2a600",
          "rob": "#ee7fac", "lsu": "#8a63d2", "frontend": "#7fb7e6", "predictor": "#b7d7f2",
          "csr": "#9aa5ad", "clock": "#191919", "other": "#d9d9d9"}


def run_report(name, stage):
    d = os.path.join(HERE, "out", name)
    base = os.path.join(d, "results/asap7/rv32_ooo/base")
    rep = os.path.join(d, "report")
    shutil.rmtree(rep, ignore_errors=True)
    # a stage's file stays until the stage has finished again
    done = [f"{base}/{s}.odb" for s in ("1_synth", "2_floorplan", "3_place", "4_cts", "5_1_grt", stage)]
    age = [os.path.getmtime(f) for f in done[:done.index(done[-1]) + 1]]
    if age != sorted(age):
        raise SystemExit(f"{name}: {stage} is older than what it is made from, the run has not got there yet")
    os.makedirs(rep, exist_ok=True)
    spef = os.path.join(base, stage + ".spef")
    env = {"PNR_ODB": f"{base}/{stage}.odb", "PNR_SDC": f"{base}/{stage}.sdc",
           "PNR_SPEF": spef if os.path.exists(spef) else "", "PNR_OUT": rep,
           "PNR_LIBS": " ".join(sorted(glob.glob(f"{d}/objects/binary_libs/asap7/*.blib"))),
           "PNR_RC": f"{ORFS}/flow/platforms/asap7/setRC.tcl"}
    r = subprocess.run(["/opt/orfs_run", "env", *[f"{k}={v}" for k, v in env.items()],
                        f"{ORFS}/tools/install/OpenROAD/bin/openroad", "-no_splash", "-exit",
                        os.path.join(HERE, "report.tcl")], capture_output=True, text=True)
    open(os.path.join(rep, "report.log"), "w").write(r.stdout + r.stderr)
    if r.returncode:
        raise SystemExit(r.stdout[-2000:] + r.stderr[-2000:])
    return rep


def read_paths(rep):
    """{tag: [{slack, start, end, gates_ps, wires_ps, points}]}"""
    out, p = collections.defaultdict(list), None
    for ln in open(os.path.join(rep, "paths.txt")):
        t = ln.split()
        if t[0] == "PATH":
            p = {"slack_ps": round(float(t[2]), 1), "start": t[3], "end": t[4], "points": []}
            out[t[1]].append(p)
        else:
            p["points"].append((t[1], float(t[2])))
    for ps in out.values():
        for p in ps:
            pts = p["points"]
            # the first point on the data path is the clock pin of the launching flop
            p["gates_ps"] = p["wires_ps"] = 0.0
            p["cells"] = 0
            for (a, ta), (b, tb) in zip(pts, pts[1:]):
                if a.rsplit("/", 1)[0] == b.rsplit("/", 1)[0] and "/" in a:
                    p["gates_ps"] += tb - ta
                    p["cells"] += 1
                else:
                    p["wires_ps"] += tb - ta
            p["gates_ps"], p["wires_ps"] = round(p["gates_ps"], 1), round(p["wires_ps"], 1)
    return out


def label_cells(rep):
    """{instance: block}, buffers the flow added included"""
    cells = blocks.read(os.path.join(rep, "design.v"))
    lab = {c[1]: b for c, b in zip(cells, blocks.assign(cells))}
    return {n.replace("\\", ""): "clock" if n.startswith(("clkbuf", "clkload", "delaybuf")) else b
            for n, b in lab.items()}


def wires_by_block(rep, lab):
    """mm of wire per block that drives it: routed, or half perimeter before that"""
    routed = {}
    csv = os.path.join(rep, "wires.csv")
    if os.path.exists(csv):
        routed = {w[1].replace("\\", ""): float(w[2]) for w in map(str.split, open(csv)) if w[0] == "drt:"}
    tot = collections.Counter()
    for ln in open(os.path.join(rep, "nets.txt")):
        n, sig, length, drv = ln.replace("\\", "").split()
        tot["clock" if sig == "CLOCK" else lab.get(drv, "other")] += routed.get(n, 0) if routed else float(length)
    return {k: round(v / 1000, 1) for k, v in tot.most_common()}


def picture(rep, lab, path, reg, img):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.collections import PatchCollection
    from matplotlib.patches import Patch, Rectangle
    plt.rcParams["font.family"] = ["Inter", "DejaVu Sans"]
    die, core = [tuple(map(float, ln.split())) for ln in open(os.path.join(rep, "outline.txt"))]
    rects, pos = collections.defaultdict(list), {}
    for ln in open(os.path.join(rep, "cells.txt")):
        n, master, x, y, w, h = ln.replace("\\", "").split()
        x, y, w, h = map(float, (x, y, w, h))
        pos[n] = (x + w / 2, y + h / 2)
        if master.startswith(("FILLER", "TAPCELL", "DECAP")):
            continue
        b = lab.get(n)
        if b is None:
            b = "clock" if n.startswith("clkbuf") else "other"
        rects[b].append(Rectangle((x, y), w, h))
    fig, ax = plt.subplots(figsize=(6.4, 6.9))
    for b, r in rects.items():
        ax.add_collection(PatchCollection(r, facecolor=COLORS[b], edgecolor="none", rasterized=True))
    # labels at the middle of each block's cells
    for b, r in rects.items():
        if b in ("other", "clock", "csr", "predictor"):
            continue
        xs = sorted(p.get_x() for p in r)
        ys = sorted(p.get_y() for p in r)
        ax.text(xs[len(xs) // 2], ys[len(ys) // 2], b, ha="center", va="center", fontsize=9,
                color="#191919", bbox=dict(fc="white", ec="none", alpha=0.8, pad=1.5))
    pts = [pos[a.rsplit("/", 1)[0]] for a, _ in reg["points"] if a.rsplit("/", 1)[0] in pos]
    ax.plot(*zip(*pts), color="#191919", lw=1.2, marker="o", ms=1.8)
    ax.add_patch(Rectangle(core[:2], core[2] - core[0], core[3] - core[1], fill=False, ec="#666666", lw=0.8))
    ax.set_xlim(die[0], die[2])
    ax.set_ylim(die[1], die[3])
    ax.set_aspect("equal")
    ax.set_xlabel("um", color="#666666")
    ax.tick_params(colors="#666666", labelsize=8)
    for s in ax.spines.values():
        s.set_visible(False)
    order = [b for b in COLORS if b in rects]
    ax.legend(handles=[Patch(color=COLORS[b], label=b) for b in order]
              + [plt.Line2D([], [], color="#191919", lw=1.2, marker="o", ms=2, label="worst path")],
              ncol=6, fontsize=7.5, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.1))
    fig.savefig(img, dpi=200, bbox_inches="tight", facecolor="white")


def before_layout(name, period, reg):
    """Register-to-register timing of the netlist the layout started from."""
    glb = lambda pin: re.sub(r"[\[\]\\\\]+", "*", pin.rsplit("/", 1)[0])
    env = dict(os.environ, PNR_LIB=blocks.LIB, PNR_NET=os.path.join(HERE, "out", name, "netlist.v"),
               PNR_TOP="ooo_core", PNR_PERIOD_PS=str(period), PNR_FROM=glb(reg["start"]), PNR_TO=glb(reg["end"]))
    t = subprocess.run(["sta", "-no_splash", "-exit", os.path.join(HERE, "before.tcl")],
                       env=env, capture_output=True, text=True).stdout
    out = {}
    for ln in t.splitlines():
        w = ln.split()
        if w and w[0] in ("WORST", "SAME"):
            out[w[0]] = {"slack_ps": round(float(w[1]), 1), "start": w[2], "end": w[3],
                         "min_period_ps": round(period - float(w[1]) / 0.95, 1)}
    if "WORST" not in out:
        raise SystemExit("before.tcl: " + t[-1500:])
    return {"worst": out["WORST"], "path_that_is_worst_after_layout": out.get("SAME")}


def power_groups(name):
    """The flow's own power report: the tool's default activity, not a program."""
    t = open(os.path.join(HERE, "out", name, "reports/asap7/rv32_ooo/base/6_finish.rpt")).read()
    t = t[t.index("finish report_power"):]
    return {g.lower(): round(float(v) * 1000, 3)
            for g, v in re.findall(r"^(Sequential|Combinational|Clock)\s+\S+\s+\S+\s+\S+\s+(\S+)", t, re.M)}


def flow_metrics(name):
    """What the flow itself logged, last stage wins."""
    m = {}
    for f in sorted(glob.glob(os.path.join(HERE, "out", name, "logs/asap7/rv32_ooo/base/*.json"))):
        for k, v in json.load(open(f)).items():
            m[k] = v
    return m


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--stage", default="6_final")
    ap.add_argument("--out", required=True)
    ap.add_argument("--img")
    ap.add_argument("--period", type=float, default=1550, help="ps, what run.py was given")
    a = ap.parse_args()
    rep = run_report(a.name, a.stage)
    paths = read_paths(rep)
    lab = label_cells(rep)
    m = flow_metrics(a.name)
    log = open(os.path.join(rep, "report.log")).read()
    lat = re.search(r"([-\d.]+) source latency.*?([-\d.]+) target latency", log, re.S)
    lat = [float(x) for x in lat.groups()]
    reg = paths["reg"][0]
    strip = lambda p: {k: v for k, v in p.items() if k != "points"}
    pick = lambda *ks: next((m[k] for k in ks if k in m), None)
    cells = collections.Counter()
    for ln in open(os.path.join(rep, "cells.txt")):
        n, master, *_ = ln.split()
        if master.startswith(("FILLER", "TAPCELL", "DECAP")):
            continue
        kind = ("hold buffers" if n.startswith("hold") else
                "clock buffers" if n.startswith(("clkbuf", "clkload")) else
                "timing and wire buffers" if re.match(r"(place|wire|output|input|max_|rebuffer|split|load_slew)", n)
                else "logic")
        cells[kind] += 1
    res = {
        "name": a.name, "stage": a.stage, "corner": "asap7 tt, 0.70 V, 25 C", "target_period_ps": a.period,
        "reg_to_reg_slack_ps": reg["slack_ps"],
        "min_period_ps": round(a.period - reg["slack_ps"] / 0.95, 1),
        "output_slack_ps": paths["outputs"][0]["slack_ps"],
        "hold_slack_ps": paths["hold"][0]["slack_ps"],
        "tns_ps": pick("finish__timing__setup__tns", "globalroute__timing__setup__tns"),
        "clock_latency_ps": lat[0],
        "skew_ps": round(lat[0] + lat[1], 1),
        "die_um2": pick("finish__design__die__area", "globalroute__design__die__area"),
        "core_um2": pick("finish__design__core__area", "globalroute__design__core__area"),
        "cell_area_um2": pick("finish__design__instance__area__stdcell", "globalroute__design__instance__area__stdcell"),
        "utilization": pick("finish__design__instance__utilization", "globalroute__design__instance__utilization"),
        "cells": dict(cells),
        "wirelength_um": pick("detailedroute__route__wirelength", "globalroute__global_route__wirelength"),
        "vias": pick("detailedroute__route__vias"),
        "route_drc_errors": pick("detailedroute__route__drc_errors"),
        "antenna_violations": pick("detailedroute__antenna__violating__nets"),
        "power_mw": m["finish__power__total"] * 1000 if "finish__power__total" in m else None,
        "power_groups_mw": power_groups(a.name) if a.stage == "6_final" else None,
        "ir_drop_mv": max((v * 1000 for k, v in m.items() if "powergrid__drop__worst" in k), default=None),
        "wirelength_by_driver_mm": wires_by_block(rep, lab),
        "worst_path": strip(reg),
        "before_layout": before_layout(a.name, a.period, reg),
        "worst_path_into": {k.rstrip("."): strip(v[0]) for k, v in paths.items() if k not in ("reg", "hold")},
    }
    rl = os.path.join(HERE, "out", a.name, "route.log")
    if os.path.exists(rl):
        cg = re.findall(r"^Total\s+(\d+)\s+(\d+)\s+([\d.]+)%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)", open(rl).read(), re.M)
        if cg:
            res["routing_demand_percent"] = float(cg[-1][2])
            res["overflow"] = int(cg[-1][5])
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    json.dump(res, open(a.out, "w"), indent=1)
    if a.img:
        picture(rep, lab, a.out, reg, a.img)
    print(json.dumps({k: v for k, v in res.items() if k != "worst_path_into"}, indent=1))


if __name__ == "__main__":
    main()
