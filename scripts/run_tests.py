#!/usr/bin/env python3
"""Directed programs on the core, every commit compared with Spike.

    run_tests.py [--cfg default,tiny] [--suite isa,traps] [--only name]

Suites:
  isa     rv32ui and rv32um from riscv-tests
  traps   tb/programs/traps, written here

Each program runs with fixed memory latency and with random latency.
"""
import argparse
import glob
import os
import sys

from simlib import BUILD, PROG, SRC, compile_elf, pmap, run

# Not run, with the reason.
SKIP = {
    "fence_i": "Zifencei is not implemented; fence.i is an illegal instruction",
    "ma_data": "needs misaligned accesses in hardware; here they trap "
               "(traps/misaligned.S)",
}


def programs(suite):
    if suite == "isa":
        isa = os.path.join(SRC, "riscv-tests", "isa")
        for ext in ("rv32ui", "rv32um"):
            for s in sorted(glob.glob(os.path.join(isa, ext, "*.S"))):
                n = os.path.basename(s)[:-2]
                if n not in SKIP:
                    yield f"{ext}-{n}", [s], ["-I", os.path.join(isa, "macros", "scalar")]
    else:
        for s in sorted(glob.glob(os.path.join(PROG, suite, "*.S"))):
            yield f"{suite}-{os.path.basename(s)[:-2]}", [s], []


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cfg", default="default,inorder,tiny")
    ap.add_argument("--suite", default="isa,traps")
    ap.add_argument("--only")
    a = ap.parse_args()
    progs = [p for s in a.suite.split(",") for p in programs(s)]
    if a.only:
        progs = [p for p in progs if a.only in p[0]]
    if not progs:
        raise SystemExit("no programs found (scripts/fetch_tests.sh?)")
    out = os.path.join(BUILD, "programs")
    elfs = pmap(lambda p: (p[0], compile_elf(os.path.join(out, p[0] + ".elf"), p[1], p[2])), progs)
    jobs = [(c, n, e, j) for c in a.cfg.split(",") for n, e in elfs for j in (0, 30)]
    res = pmap(lambda t: (t, run(t[0], t[2], lat=10, jitter=t[3], seed=7, max_cycles=2000000)), jobs)
    bad = 0
    for (c, n, _, j), (ok, txt) in res:
        if not ok:
            bad += 1
            if bad <= 5:
                print(f"FAIL {c} {n} jitter {j}\n{txt}")
            else:
                print(f"FAIL {c} {n} jitter {j}")
    print(f"directed: {len(jobs) - bad} of {len(jobs)} passed "
          f"({len(progs)} programs, {a.cfg}, fixed and random latency)")
    if "isa" in a.suite and not a.only:
        for n, why in SKIP.items():
            print(f"  not run: {n}: {why}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
