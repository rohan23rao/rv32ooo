#!/usr/bin/env python3
"""Tables and plots for the README and docs/results.md, from results/v*/.

    scripts/report.py            print the Markdown tables
    scripts/report.py --plots    also write docs/img/*.png

Every number in the documents comes from here. Something that was not measured
prints as "not run".
"""
import argparse
import glob
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IMG = os.path.join(ROOT, "docs", "img")
BENCH = ["dhrystone", "coremark", "chase", "loop", "branchy", "matmul"]
BLOCKS = [("rename", "rename"), ("issue_queue", "issue queue"), ("execute", "execute, registers"),
          ("lsu", "load/store queues"), ("rob", "ROB"), ("frontend", "front end"),
          ("dcache", "D-cache control"), ("ooo_core", "core without caches"),
          ("ooo_top", "core with caches")]
STALLS = [("retiring", "retiring"), ("waiting_on_load", "waiting on a load"),
          ("long_latency_unit", "multiply or divide"), ("executing", "other instruction not done"),
          ("mispredict_recovery", "mispredict recovery"), ("waiting_on_store", "waiting on a store"),
          ("front_end_empty", "front end empty")]
DISPATCH = [("two", "two sent"), ("one", "one sent"), ("front_end_empty", "front end empty"),
            ("mispredict_recovery", "mispredict recovery"), ("rob_full", "ROB full"),
            ("issue_queue_full", "issue queue full"), ("load_store_queue_full", "load/store queue full"),
            ("no_checkpoint", "no checkpoint"), ("serialized", "CSR alone")]
LAT = [("alu_to_alu", "ALU to ALU"), ("load_to_use", "load to use, hit"),
       ("store_to_load_to_store", "store, load it back, store it again"), ("multiply", "multiply"),
       ("divide", "divide"), ("mispredict_penalty", "mispredict")]
NOT_RUN = "not run"


def read(path):
    try:
        with open(path) as f:
            return json.load(f)
    except FileNotFoundError:
        return None


def load():
    out = {}
    dirs = [p for p in glob.glob(os.path.join(ROOT, "results", "v*")) if os.path.isdir(p)]
    for d in sorted(dirs, key=lambda p: int(os.path.basename(p)[1:])):
        out[os.path.basename(d)] = {
            "bench": read(os.path.join(d, "bench.json")),
            "power": read(os.path.join(d, "power.json")),
            "synth": {b: read(os.path.join(d, "synth", b + ".json")) for b, _ in BLOCKS},
            "layout": {os.path.basename(p)[7:-5]: read(p)
                       for p in sorted(glob.glob(os.path.join(d, "layout_*.json")))}}
    return out


def fmt(x, nd=2):
    return NOT_RUN if x is None else f"{x:,.{nd}f}"


def ipc(r, b, kind="ooo"):
    return r["bench"]["benchmarks"][b][kind]["ipc"]


def period(r, block="ooo_top"):
    s = r["synth"][block]
    return None if s is None else s["min_period_ns"]


def slow(r, block="ooo_top"):
    s = r["synth"][block]
    return None if s is None else s.get("corners", {}).get("ss")


def mips(r, b, kind="ooo"):
    p = period(r)
    return None if p is None else ipc(r, b, kind) * 1000 / p


def energy(r, b):
    p = r["power"] and r["power"]["programs"].get(b)
    return None if not p else p["energy_per_instruction_pj"]


def table(head, rows):
    print("| " + " | ".join(head) + " |")
    print("|" + "---|" * len(head))
    for row in rows:
        print("| " + " | ".join(str(c) for c in row) + " |")
    print()


def tables(res):
    vs = list(res)
    last = vs[-1]
    print("### Summary\n")
    table(["", "clock, ns", "clock, MHz", "IPC, CoreMark", "IPC, Dhrystone", "M instr / s, CoreMark",
           "M instr / s, Dhrystone", "pJ / instr, CoreMark", "cells", "flops"],
          [[f"**{v}**", fmt(period(r)), fmt(1000 / period(r), 0), fmt(ipc(r, "coremark")),
            fmt(ipc(r, "dhrystone")), fmt(mips(r, "coremark"), 0), fmt(mips(r, "dhrystone"), 0),
            fmt(energy(r, "coremark"), 1), fmt(r["synth"]["ooo_top"]["cells"], 0),
            fmt(r["synth"]["ooo_top"]["flops"], 0)] for v, r in reversed(res.items())])
    print("### IPC, out of order / in-order issue\n")
    table([""] + BENCH, [[f"**{v}**"] + [f"{ipc(r, b):.2f} / {ipc(r, b, 'inorder'):.2f}" for b in BENCH]
                         for v, r in reversed(res.items())])
    print("### Million instructions per second, out of order\n")
    table([""] + BENCH, [[f"**{v}**"] + [fmt(mips(r, b), 0) for b in BENCH] for v, r in reversed(res.items())])
    print("### Latency, cycles\n")
    table([""] + vs, [[n] + [f"{r['bench']['latency']['ooo'][k]:.1f}" for r in res.values()] for k, n in LAT])
    print("### Clock period by block, ns, typical corner\n")
    table([""] + vs, [[n] + [fmt(period(r, b)) for r in res.values()] for b, n in BLOCKS])
    print("### Clock period by block, ns, slow corner\n")
    table([""] + vs, [[n] + [fmt(slow(r, b)) for r in res.values()] for b, n in BLOCKS])
    print("### Cells by block\n")
    table([""] + vs, [[n] + [fmt(r["synth"][b] and r["synth"][b]["cells"], 0) for r in res.values()]
                      for b, n in BLOCKS])
    for title, prefix, names in (("What the commit stage did, percent of cycles", "commit.", STALLS),
                                 ("What dispatch did, percent of cycles", "dispatch.", DISPATCH)):
        for v in vs:
            print(f"### {title}, {v}\n")
            rows = []
            for k, n in names:
                rows.append([n] + [f"{100 * d[prefix + k] / d['cycles']:.1f}" for d in
                                   (res[v]["bench"]["benchmarks"][b]["ooo"] for b in BENCH)])
            table([""] + BENCH, rows)
    print("### Power and energy at each version's own clock\n")
    rows = []
    for v, r in reversed(res.items()):
        for b, p in (r["power"]["programs"].items() if r["power"] else []):
            g = p["groups_mw"]
            rows.append([f"**{v}**", b, fmt(p["power_mw"]), fmt(g["sequential"]["total"]),
                         fmt(g["combinational"]["total"]), fmt(g["clock"]["total"]),
                         fmt(p["energy_per_instruction_pj"], 1), f"{p['annotated_percent']:.2f}", p["replay"]])
    table(["", "program", "mW", "flops, mW", "gates, mW", "clock gates, mW", "pJ / instr",
           "nets annotated, %", "replay against RTL"], rows)
    blk = res[last]["power"] and res[last]["power"]["programs"]["coremark"].get("blocks_mw")
    if blk:
        print(f"### Power by block, mW, CoreMark, {last}\n")
        tot = lambda d: d["flops"] + d["clock_gates"] + d["gates"]
        table(["", "flops", "clock gates", "gates", "sum"],
              [[b, fmt(d["flops"]), fmt(d["clock_gates"]), fmt(d["gates"]), fmt(tot(d))]
               for b, d in sorted(blk.items(), key=lambda kv: -tot(kv[1]))])
    layout_table(res)
    sweep = read(os.path.join(ROOT, "results", "v2", "sweep.json"))
    if sweep:
        print("### IPC of v2 with other structure sizes\n")
        table([""] + BENCH, [[k] + [fmt(x[b]) for b in BENCH] for k, x in sweep["ipc"].items()])
    steps = read(os.path.join(ROOT, "results", "v4", "steps.json"))
    if steps:
        print("### Steps to v4\n")
        table(["", "clock, ns", "cells", "area, um2", "matmul, pJ / instr", "branchy, pJ / instr"],
              [[s["step"], fmt(s["period_ns"]), fmt(s["cells"], 0), fmt(s["area_um2"], 0),
                fmt(s["pj"]["matmul"]), fmt(s["pj"]["branchy"])] for s in steps["steps"]])


def layout_table(res):
    lay = [(f"{v}, {k.removesuffix('_grt')}", d, res[v]) for v in res for k, d in res[v]["layout"].items()]
    if not lay:
        return
    print("### Layout\n")
    g = lambda d, *k: d.get(k[0]) if len(k) == 1 else (d.get(k[0]) or {}).get(k[1])
    rows = [("how far", lambda d, r: {"6_final": "routed, extracted", "5_1_grt": "global route"}[d["stage"]]),
            ("clock before layout, register to register, ns",
             lambda d, r: fmt(d["before_layout"]["worst"]["min_period_ps"] / 1000)),
            ("clock after layout, register to register, ns", lambda d, r: fmt(d["min_period_ps"] / 1000)),
            ("period asked for, ns", lambda d, r: fmt(d["target_period_ps"] / 1000)),
            ("setup slack, register to register, ps", lambda d, r: fmt(d["reg_to_reg_slack_ps"], 0)),
            ("setup slack to the outputs, ps", lambda d, r: fmt(d["output_slack_ps"], 0)),
            ("TNS, ps", lambda d, r: fmt(d["tns_ps"], 0)),
            ("worst hold slack, ps", lambda d, r: fmt(d["hold_slack_ps"], 1)),
            ("clock skew, ps", lambda d, r: fmt(d.get("skew_ps"), 0)),
            ("utilization, %", lambda d, r: fmt(100 * d["utilization"], 1)),
            ("cell area, um2", lambda d, r: fmt(d["cell_area_um2"], 0)),
            ("wire length, mm", lambda d, r: fmt(d["wirelength_um"] and d["wirelength_um"] / 1000, 0)),
            ("routing demand, % of tracks", lambda d, r: fmt(d.get("routing_demand_percent"), 1)),
            ("global routing overflow", lambda d, r: fmt(d.get("overflow"), 0)),
            ("router DRC errors left", lambda d, r: fmt(d["route_drc_errors"], 0)),
            ("hold buffers", lambda d, r: fmt(g(d, "cells", "hold buffers") or 0, 0)),
            ("clock buffers", lambda d, r: fmt(g(d, "cells", "clock buffers"), 0)),
            ("power, mW", lambda d, r: fmt(d.get("power_mw"), 1)),
            ("worst IR drop, mV", lambda d, r: fmt(d.get("ir_drop_mv"), 1) if d.get("ir_drop_mv") else NOT_RUN)]
    table([""] + [n for n, _, _ in lay], [[n] + [f(d, r) for _, d, r in lay] for n, f in rows])


INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
CAT = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac"]
GREY, GREY2 = "#d9d9d9", "#9a9a9a"


def style():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    plt.rcParams.update({"font.family": ["Inter", "DejaVu Sans"], "font.size": 9, "text.color": INK,
                         "axes.edgecolor": GRID, "axes.labelcolor": INK2, "xtick.color": INK2,
                         "ytick.color": INK2, "axes.spines.top": False, "axes.spines.right": False,
                         "axes.spines.left": False, "axes.axisbelow": True, "savefig.dpi": 200})
    return plt


def save(fig, name):
    fig.savefig(os.path.join(IMG, name), bbox_inches="tight", facecolor="white")


def by_version(plt, res, value, names, title, name, nd):
    vs = list(res)
    fig, axes = plt.subplots(1, len(names), figsize=(2.5 * len(names), 2.5), sharey=True)
    for ax, b in zip(axes, names):
        ys = [value(res[v], b) for v in vs]
        ax.bar(vs, [y or 0 for y in ys], width=0.6, color=CAT[0])
        for i, y in enumerate(ys):
            ax.text(i, y or 0, f" {fmt(y, nd)}", ha="center", va="bottom", fontsize=8)
        ax.set_title(b, fontsize=9, loc="left")
        ax.grid(axis="y", color=GRID, lw=0.8)
        ax.tick_params(length=0)
    fig.suptitle(title, x=0.07, ha="left", fontsize=10.5, fontweight="bold", y=1.04)
    fig.subplots_adjust(wspace=0.12)
    save(fig, name)
    plt.close(fig)


def plots(res):
    plt = style()
    os.makedirs(IMG, exist_ok=True)
    last = res[list(res)[-1]]
    by_version(plt, res, mips, ["coremark", "dhrystone", "matmul", "branchy"],
               "Million instructions per second (IPC x clock, ASAP7 typical, synthesis)", "speed.png", 0)
    by_version(plt, res, energy, ["coremark", "dhrystone", "matmul", "branchy"],
               "Energy per instruction, pJ (netlist, recorded activity, no clock tree, no SRAM)",
               "energy.png", 1)

    fig, ax = plt.subplots(figsize=(7, 2.7))
    for k, (kind, label) in enumerate((("ooo", "out of order"), ("inorder", "in-order issue"))):
        xs = [i + (k - 0.5) * 0.36 for i in range(len(BENCH))]
        ys = [ipc(last, b, kind) for b in BENCH]
        ax.bar(xs, ys, width=0.33, color=CAT[k], label=label)
        for x, y in zip(xs, ys):
            ax.text(x, y + 0.02, f"{y:.2f}", ha="center", va="bottom", fontsize=7.5)
    ax.set_xticks(range(len(BENCH)), BENCH)
    ax.tick_params(length=0)
    ax.grid(axis="y", color=GRID, lw=0.8)
    ax.set_title(f"Instructions per cycle, {list(res)[-1]}", loc="left", fontsize=10.5, fontweight="bold")
    ax.legend(frameon=False, ncol=2, loc="upper right", fontsize=8)
    ax.set_ylim(0, 1.95)
    save(fig, "ipc.png")
    plt.close(fig)

    colors = [GREY, CAT[0], CAT[1], CAT[2], CAT[3], CAT[4], GREY2]
    fig, ax = plt.subplots(figsize=(7.4, 2.9))
    for i, b in enumerate(reversed(BENCH)):
        d, x = last["bench"]["benchmarks"][b]["ooo"], 0
        for (k, _), c in zip(STALLS, colors):
            w = 100 * d["commit." + k] / d["cycles"]
            ax.barh(i, w, left=x, height=0.62, color=c, edgecolor="white", lw=1.2)
            if w >= 7:
                ax.text(x + w / 2, i, f"{w:.0f}", ha="center", va="center", fontsize=8)
            x += w
    ax.set_yticks(range(len(BENCH)), list(reversed(BENCH)))
    ax.tick_params(length=0)
    ax.set_xlim(0, 100)
    ax.set_xlabel("percent of cycles")
    ax.legend(handles=[plt.Rectangle((0, 0), 1, 1, color=c) for c in colors], labels=[n for _, n in STALLS],
              frameon=False, ncol=4, loc="upper left", bbox_to_anchor=(-0.13, -0.2), fontsize=8)
    ax.set_title(f"What the oldest instruction was doing, {list(res)[-1]}", loc="left", fontsize=10.5,
                 fontweight="bold")
    save(fig, "stalls.png")
    plt.close(fig)

    blk = last["power"] and last["power"]["programs"]["coremark"].get("blocks_mw")
    if blk:
        tot = lambda d: d["flops"] + d["clock_gates"] + d["gates"]
        names = sorted(blk, key=lambda b: tot(blk[b]))
        fig, ax = plt.subplots(figsize=(7, 3.4))
        for i, b in enumerate(names):
            x = 0
            for (k, _), c in zip((("flops", 0), ("clock_gates", 0), ("gates", 0)), CAT):
                ax.barh(i, blk[b][k], left=x, height=0.62, color=c, edgecolor="white", lw=1)
                x += blk[b][k]
            ax.text(x + 0.02, i, f"{x:.2f}", va="center", fontsize=8)
        ax.set_yticks(range(len(names)), names)
        ax.tick_params(length=0)
        ax.grid(axis="x", color=GRID, lw=0.8)
        ax.set_xlabel("mW")
        ax.legend(handles=[plt.Rectangle((0, 0), 1, 1, color=c) for c in CAT[:3]],
                  labels=["flops", "clock gates", "gates"], frameon=False, loc="lower right", fontsize=8)
        ax.set_title(f"Power by block, CoreMark, {list(res)[-1]}", loc="left", fontsize=10.5, fontweight="bold")
        save(fig, "power_blocks.png")
        plt.close(fig)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--plots", action="store_true")
    a = ap.parse_args()
    res = load()
    tables(res)
    if a.plots:
        plots(res)


if __name__ == "__main__":
    main()
