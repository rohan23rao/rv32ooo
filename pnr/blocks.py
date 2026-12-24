#!/usr/bin/env python3
"""Say which block every cell of a flat netlist belongs to.

  blocks.py NETLIST OUT

A flip-flop keeps its hierarchical name through synthesis. Gates do not, so a
gate goes to the block most of its neighbours are in, starting from the
flip-flops. Used to color the layout and to fill the regions of regions.tcl.
Writes one line per cell: block, area in um2, instance.
"""
import collections
import re
import sys

LIB = "/opt/pdk/asap7/merged/asap7_rvt_tt.lib"
PREFIX = [("u_icache.", "icache"), ("u_dcache.", "dcache"),
          ("u_exec.u_rf.", "regfile"), ("u_exec.", "execute"), ("u_iq.", "issue"),
          ("u_rename.", "rename"), ("u_rob.", "rob"), ("u_lsu.", "lsu"),
          ("u_frontend.u_bpred.", "predictor"), ("u_frontend.", "frontend"), ("u_csr.", "csr")]


def areas():
    a, cell = {}, None
    for ln in open(LIB, errors="replace"):
        m = re.match(r'\s*cell\s*\(\s*"?(\w+)', ln)
        if m:
            cell = m.group(1)
        m = re.match(r"\s*area\s*:\s*([\d.]+)", ln)
        if m and cell:
            a.setdefault(cell, float(m.group(1)))
    return a


def read(path):
    """[(cell type, instance, {pin: net})]"""
    cells, cur = [], None
    for ln in open(path):
        m = re.match(r"\s+(\w+_ASAP7_75t_\w+)\s+(\\?\S+)\s+\($", ln)
        if m:
            cur = (m.group(1), m.group(2).lstrip("\\"), {})
            cells.append(cur)
            continue
        m = re.match(r"\s+\.(\w+)\(\s*(\\?\S+?)\s*(?:\[(\d+)\])?\s*\),?$", ln)
        if m and cur:
            cur[2][m.group(1)] = m.group(2) + (f"[{m.group(3)}]" if m.group(3) else "")
    return cells


def assign(cells):
    drv, sinks = {}, collections.defaultdict(list)
    label = {}
    for i, (typ, name, pins) in enumerate(cells):
        for p, n in pins.items():
            if p in ("Y", "Q", "QN", "H", "L", "CON", "SN"):
                drv[n] = i
            elif p not in ("CLK", "GCLK"):
                sinks[n].append(i)
        for pre, blk in PREFIX:
            if name.removeprefix("u_core.").startswith(pre):
                label[i] = blk
                break
    fixed = set(label)
    for _ in range(12):
        new = dict(label)
        for i, (typ, name, pins) in enumerate(cells):
            if i in fixed:
                continue
            score = collections.Counter()
            for p, n in pins.items():
                if n not in drv:
                    continue
                ends = [drv[n]] + sinks[n]
                if len(ends) > 40:        # says nothing about where a cell belongs
                    continue
                for j in ends:
                    if j != i and j in label:
                        score[label[j]] += 1 / (len(ends) - 1)
            if score:
                new[i] = max(sorted(score), key=score.get)
        label = new
    return [label.get(i, "other") for i in range(len(cells))]


def main():
    cells = read(sys.argv[1])
    a = areas()
    tot = collections.Counter()
    with open(sys.argv[2], "w") as f:
        for (typ, name, _), blk in zip(cells, assign(cells)):
            tot[blk] += a[typ]
            f.write(f"{blk} {a[typ]:.5f} {name}\n")
    print("  ".join(f"{b} {v:.0f}" for b, v in tot.most_common()), "um2")


if __name__ == "__main__":
    main()
