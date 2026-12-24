#!/usr/bin/env python3
"""Draws one mispredict from a simulation trace, for docs/recovery.md.

    make waves ELF=build/bench/branchy.elf      writes a trace
    scripts/waveform.py TRACE [--nth 20]        docs/img/recovery_wave.png

Values are the ones right before the clock edge that ends each cycle.
"""
import argparse
import bisect
import os
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INK, INK2, GRID, BLUE, RED = "#191919", "#666666", "#e6e6e6", "#257de0", "#b85450"

ones = lambda v: str(v.count("1"))
hexa = lambda v: f"{int(v, 2):x}"
SIGNALS = [  # label, signal, how to print it (None: a single bit)
    ("branch in X is wrong", "u_exec.br_x.mispredict", None),
    ("br: mispredict, registered", "u_exec.br_o.mispredict", None),
    ("fetch pc", "u_fetch.pc_q", lambda v: f"{int(v, 2) * 4:x}"[-4:]),
    ("fetch buffer, entries", "u_fetch.fb_count", lambda v: str(int(v, 2))),
    ("renamed this cycle", "u_core.disp_valid", ones),
    ("ROB tail", "u_rob.tail_q", hexa),
    ("free list head", "u_free_list.head_q", hexa),
    ("issue queue, entries", "u_iq.valid_q", ones),
    ("selected this cycle", "u_core.iss_valid", ones),
    ("in X", "u_exec.x_valid_q", ones),
]
VALID = {"u_exec.br_x.mispredict": "u_exec.br_x.valid", "u_exec.br_o.mispredict": "u_exec.br_o.valid"}
CLK = "u_core.clk"


def load(path, want):
    """{signal: (times, values)} out of a VCD"""
    ids, scope, sig = {}, [], {w: ([], []) for w in want}
    with open(path) as f:
        for ln in f:
            t = ln.split()
            if not t:
                continue
            if t[0] == "$scope":
                scope.append(t[2])
            elif t[0] == "$upscope":
                scope.pop()
            elif t[0] == "$var":
                n = ".".join(scope + [t[4]])
                for w in want:
                    if n.endswith("." + w):
                        ids.setdefault(t[3], set()).add(w)
            elif t[0] == "$enddefinitions":
                break
        now = 0
        for ln in f:
            if ln[0] == "#":
                now = int(ln[1:])
                continue
            val, i = (ln[1:].split() if ln[0] == "b" else (ln[0], ln[1:].strip()))
            for w in ids.get(i, ()):
                sig[w][0].append(now)
                sig[w][1].append(val)
    missing = [w for w in want if not sig[w][0]]
    if missing:
        raise SystemExit(f"not in the trace: {missing}")
    return sig


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("trace", help=".fst or .vcd")
    ap.add_argument("--nth", type=int, default=20, help="which mispredict of the run")
    ap.add_argument("--out", default=os.path.join(ROOT, "docs/img/recovery_wave.png"))
    a = ap.parse_args()
    want = [CLK] + [s for _, s, _ in SIGNALS] + list(VALID.values())
    if a.trace.endswith(".fst"):
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(["fst2vcd", a.trace, "-o", d + "/t.vcd"], check=True)
            sig = load(d + "/t.vcd", want)
    else:
        sig = load(a.trace, want)
    edges = [t for t, v in zip(*sig[CLK]) if v == "1"]

    def at(name, cyc):
        if cyc + 1 >= len(edges):
            raise SystemExit("the trace ends too early")
        times, vals = sig[name]
        v = vals[bisect.bisect_right(times, edges[cyc + 1] - 1) - 1]
        return "0" if name in VALID and at(VALID[name], cyc) == "0" else v

    wrong = [c for c in range(1, len(edges) - 2) if at("u_exec.br_x.mispredict", c) == "1"]
    c0 = wrong[a.nth] - 1
    n = 11

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    plt.rcParams["font.family"] = ["Inter", "DejaVu Sans"]
    fig, ax = plt.subplots(figsize=(9, 4.1))
    for c in range(n + 1):
        ax.axvline(c, color=GRID, lw=0.8, zorder=0)
    for c in range(n):
        ax.text(c + 0.5, 0.75, f"{c - 1}", ha="center", color=INK2, fontsize=8)
    ax.text(-0.1, 0.75, "cycle", ha="right", color=INK2, fontsize=8)
    for r, (label, name, show) in enumerate(SIGNALS):
        y = -r
        ax.text(-0.1, y + 0.25, label, ha="right", va="center", fontsize=8.5, color=INK)
        vals = [at(name, c0 + c) for c in range(n)]
        if show is None:
            xs, ys = [], []
            for c, v in enumerate(vals):
                xs += [c, c + 1]
                ys += [y + 0.5 * (v == "1")] * 2
            ax.plot(xs, ys, color=RED, lw=1.6)
            continue
        c = 0
        while c < n:
            e = c
            while e < n and vals[e] == vals[c]:
                e += 1
            ax.plot([c, c + 0.07, e - 0.07, e, e - 0.07, c + 0.07, c],
                    [y + 0.25, y + 0.5, y + 0.5, y + 0.25, y, y, y + 0.25], color=BLUE, lw=1.1)
            ax.text((c + e) / 2, y + 0.24, show(vals[c]), ha="center", va="center", fontsize=8, color=INK)
            c = e
    ax.set_xlim(-0.05, n)
    ax.set_ylim(-len(SIGNALS) + 0.8, 1.1)
    ax.axis("off")
    fig.savefig(a.out, dpi=200, bbox_inches="tight", facecolor="white")
    print(f"mispredict {a.nth} of {len(wrong)}, cycle {c0 + 1} of the trace")


if __name__ == "__main__":
    main()
