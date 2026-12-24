#!/usr/bin/env python3
"""Run the benchmarks and write results/<version>/bench.json.

Every benchmark runs on the out-of-order core and on the same core issuing in
order, with the Spike comparison on. Only the region between roi_begin() and
roi_end() is counted. The memory answers after a fixed number of cycles.

Usage:
    scripts/bench.py                       # print
    scripts/bench.py --out results/v1/bench.json
    scripts/bench.py --only matmul
"""
import argparse
import json
import os
import re
import sys

from simlib import BUILD, PROG, SRC, compile_elf, pmap, run

B = os.path.join(PROG, "bench")
CM = os.path.join(SRC, "coremark")
DH = os.path.join(SRC, "riscv-tests", "benchmarks", "dhrystone")
COMMON = [os.path.join(B, "crt0.S"), os.path.join(B, "lib.c")]
# no built-in calls behind the library's back, no jump tables in memory
FLAGS = ["-O2", "-I", B, "-fno-builtin", "-fno-tree-loop-distribute-patterns", "-w"]

DHRY_RUNS = 500       # fixed in dhrystone.h
CM_ITER = 2

BENCH = {
    "dhrystone": ([os.path.join(DH, "dhrystone.c"), os.path.join(DH, "dhrystone_main.c")],
                  ["-I", os.path.join(B, "dhrystone"), "-I", DH, "-std=gnu89"]),
    "coremark": ([os.path.join(CM, f) for f in ("core_list_join.c", "core_main.c", "core_matrix.c",
                                                "core_state.c", "core_util.c")]
                 + [os.path.join(B, "coremark", "core_portme.c")],
                 ["-I", os.path.join(B, "coremark"), "-I", CM, f"-DITERATIONS={CM_ITER}",
                  "-DPERFORMANCE_RUN=1", "-DTOTAL_DATA_SIZE=2000"]),
    "chase":   ([os.path.join(B, "chase.c")], []),
    "loop":    ([os.path.join(B, "loop.c")], []),
    "branchy": ([os.path.join(B, "branchy.c")], []),
    "matmul":  ([os.path.join(B, "matmul.c")], []),
}
LATENCY = ([os.path.join(B, "latency.S"), os.path.join(B, "latency_main.c")], [])


def check_output(name, text):
    """The two standard benchmarks report their own result as text."""
    if name == "coremark" and "Correct operation validated" not in text:
        raise SystemExit(f"coremark did not validate:\n{text}")
    if name == "dhrystone":
        want = {"Int_Glob": "5", "Bool_Glob": "1", "Arr_1_Glob[8]": "7",
                "Arr_2_Glob[8][7]": str(DHRY_RUNS + 10), "Int_1_Loc": "5",
                "Int_2_Loc": "13", "Int_3_Loc": "7", "Enum_Loc": "1"}
        got = dict(re.findall(r"^(\S+):\s+(\S+)$", text, re.M))
        for k, v in want.items():
            if got.get(k) != v:
                raise SystemExit(f"dhrystone: {k} is {got.get(k)}, should be {v}")


def one(job):
    name, cfg, elf, lat = job
    st = os.path.join(BUILD, "bench", f"{name}.{cfg}.json")
    ok, txt = run(cfg, elf, lat=lat, stats=st, max_cycles=50_000_000)
    if not ok:
        raise SystemExit(f"{name} on {cfg} failed:\n{txt}")
    s = json.load(open(st))
    check_output(name, s["console"])
    con = s.pop("console")
    s["ipc"] = round(s["instructions"] / s["cycles"], 4)
    return name, cfg, s, con


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out")
    ap.add_argument("--only")
    ap.add_argument("--lat", type=int, default=20, help="memory latency, cycles")
    a = ap.parse_args()
    os.makedirs(os.path.join(BUILD, "bench"), exist_ok=True)
    todo = {k: v for k, v in BENCH.items() if not a.only or k == a.only}
    if not a.only:
        todo["latency"] = LATENCY
    elfs = dict(pmap(lambda kv: (kv[0], compile_elf(
        os.path.join(BUILD, "bench", kv[0] + ".elf"), COMMON + kv[1][0], FLAGS + kv[1][1])),
        todo.items()))
    jobs = [(n, c, elfs[n], a.lat) for n in todo for c in ("default", "inorder")]
    out = {"memory_latency_cycles": a.lat, "compiler": "gcc -O2, rv32im",
           "benchmarks": {}, "latency": {}}
    for name, cfg, s, con in pmap(one, jobs):
        key = "ooo" if cfg == "default" else "inorder"
        if name == "latency":
            out["latency"][key] = {k: int(v) / 100 for k, v in
                                   (l.split() for l in con.strip().splitlines())}
        else:
            out["benchmarks"].setdefault(name, {})[key] = s

    print(f"{'':<11}{'instr':>9}{'IPC':>7}{'in-order':>10}{'gain':>7}{'mispred':>9}{'D$ miss':>9}")
    for n, r in out["benchmarks"].items():
        o, i = r["ooo"], r["inorder"]
        print(f"{n:<11}{o['instructions']:>9}{o['ipc']:>7.2f}{i['ipc']:>10.2f}"
              f"{o['ipc'] / i['ipc']:>7.2f}{o['mispredicts']:>9}{o['dcache_misses']:>9}")
    if out["latency"]:
        print("latency, cycles:", out["latency"]["ooo"])
    if a.out:
        os.makedirs(os.path.dirname(a.out), exist_ok=True)
        with open(a.out, "w") as f:
            json.dump(out, f, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
