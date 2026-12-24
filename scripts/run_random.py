#!/usr/bin/env python3
"""Random programs, every commit compared with Spike, and the coverage check.

    run_random.py [--cfg default] [--count 1000] [--seed 1] [--no-cov]

Memory latency and jitter are random per program. A failing program is kept
under build/fail with its seed, so `run_random.py --seed N --count 1` repeats
it.
"""
import argparse
import collections
import hashlib
import os
import random
import re
import shutil
import sys
import time

from randprog import generate
from simlib import BUILD, compile_elf, pmap, run

# Bins a configuration cannot reach, with the reason.
_TINY_IQ = "the issue queue has two entries"
_ONE_CKPT = "one checkpoint: a second branch waits at rename"
_IN_ORDER = "issuing in order, the older store has computed its address first"
UNREACHABLE = {
    "default": {},
    "inorder": {
        "forward.load_waits_for_address": _IN_ORDER,
    },
    "tiny": {
        "issue.3_per_cycle": _TINY_IQ,
        "kill.nested_checkpoint": _ONE_CKPT,
        "rename.checkpoint_freed_and_taken":
            "one checkpoint: a branch takes one that was free when the cycle began",
    },
}


def one(cfg, seed, work, cov):
    src = os.path.join(work, f"r{seed}.S")
    elf = src[:-2] + ".elf"
    if not os.path.exists(elf):
        with open(src, "w") as f:
            f.write(generate(seed))
        compile_elf(elf, [src])
    r = random.Random(seed ^ 0x5eed)
    opts = dict(lat=r.choice([0, 1, 3, 10, 20, 28, 40]), jitter=r.choice([0, 2, 20]), seed=seed,
                max_cycles=3000000)
    if cov:
        opts["cov"] = os.path.join(work, f"r{seed}.{cfg}.cov")
    ok, txt = run(cfg, elf, **opts)
    return seed, ok, txt, opts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cfg", default="default")
    ap.add_argument("--count", type=int, default=1000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--no-cov", action="store_true")
    ap.add_argument("--show-cov", action="store_true")
    a = ap.parse_args()
    # programs are kept between runs, until the generator changes
    gen = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "randprog.py"), "rb").read()
    work = os.path.join(BUILD, "random", hashlib.sha1(gen).hexdigest()[:8])
    os.makedirs(work, exist_ok=True)
    rc = 0
    for cfg in a.cfg.split(","):
        t0 = time.time()
        res = pmap(lambda s: one(cfg, s, work, not a.no_cov), range(a.seed, a.seed + a.count))
        commits = traps = cycles = bad = 0
        cov = collections.Counter()
        for seed, ok, txt, opts in res:
            m = re.search(r"commits (\d+) traps (\d+) cycles (\d+)", txt)
            if m:
                commits, traps, cycles = (x + int(y) for x, y in
                                          zip((commits, traps, cycles), m.groups()))
            if not ok:
                bad += 1
                keep = os.path.join(BUILD, "fail")
                os.makedirs(keep, exist_ok=True)
                shutil.copy2(os.path.join(work, f"r{seed}.S"), keep)
                if bad <= 3:
                    print(f"FAIL {cfg} seed {seed} lat {opts['lat']} jitter {opts['jitter']}\n{txt}")
            elif "cov" in opts:
                for line in open(opts["cov"]):
                    n, c = line.rsplit(" ", 1)
                    cov[n] += int(c)
        print(f"random, {cfg}: {a.count - bad} of {a.count} programs passed, "
              f"{commits:,} instructions, {traps:,} traps, {cycles:,} cycles "
              f"({time.time() - t0:.0f} s)")
        rc |= bad > 0
        if not a.no_cov and not bad:
            empty = [n for n, c in cov.items() if c == 0]
            allowed = UNREACHABLE[cfg]
            missing = [n for n in empty if n not in allowed]
            wrong = [n for n in allowed if cov[n] > 0]
            print(f"  coverage: {len(cov) - len(empty)} of {len(cov)} bins hit"
                  + (f", {len(empty) - len(missing)} listed as unreachable" if allowed else ""))
            for n in missing:
                print(f"  EMPTY {n}")
            for n in wrong:
                print(f"  {n} was hit but is listed as unreachable")
            if a.show_cov:
                for n, c in cov.items():
                    print(f"    {c:>10}  {n}")
            rc |= bool(missing or wrong)
    return rc


if __name__ == "__main__":
    sys.exit(main())
