#!/usr/bin/env python3
"""IPC with one structure made larger or smaller at a time: shows which one is
too small. Usage: sweep.py [--out FILE] [--lat 20]"""
import argparse
import json
import os
import subprocess
import sys

from bench import BENCH, COMMON, FLAGS, one
from simlib import BUILD, JOBS, ROOT, compile_elf, pmap

SIZES = {
    "base": {},
    "2 checkpoints": {"CKPT": 2},
    "8 checkpoints": {"CKPT": 8},
    "ROB 64, 96 registers": {"ROB": 64, "NPHYS": 96},
    "IQ 8": {"IQ": 8},
    "IQ 32": {"IQ": 32},
    "LQ 16, SQ 16": {"LQ": 16, "SQ": 16},
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out")
    ap.add_argument("--lat", type=int, default=20)
    a = ap.parse_args()
    cfgs = {}
    args = []
    for label, d in SIZES.items():
        name = "sw_" + ("_".join(f"{k.lower()}{v}" for k, v in d.items()) or "base")
        cfgs[label] = name
        args.append(f"DEF_{name}=" + " ".join(f"+define+OOO_{k}={v}" for k, v in d.items()))
    subprocess.run(["make", "-C", os.path.join(ROOT, "sim"), f"-j{JOBS}", "build", "JOBS=1",
                    "CONFIGS=" + " ".join(cfgs.values()), *args], check=True,
                   stdout=subprocess.DEVNULL)
    os.makedirs(os.path.join(BUILD, "bench"), exist_ok=True)
    elfs = dict(pmap(lambda n: (n, compile_elf(os.path.join(BUILD, "bench", n + ".elf"),
                                               COMMON + BENCH[n][0], FLAGS + BENCH[n][1])), BENCH))
    rows = {}
    for n, cfg, s, _ in pmap(one, [(n, c, elfs[n], a.lat) for c in cfgs.values() for n in BENCH]):
        rows.setdefault(cfg, {})[n] = s["ipc"]
    print(f"{'':<22}" + "".join(f"{n:>11}" for n in BENCH))
    for label, cfg in cfgs.items():
        print(f"{label:<22}" + "".join(f"{rows[cfg][n]:>11.3f}" for n in BENCH))
    if a.out:
        with open(a.out, "w") as f:
            json.dump({"memory_latency_cycles": a.lat,
                       "ipc": {lb: rows[c] for lb, c in cfgs.items()}}, f, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
