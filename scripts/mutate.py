#!/usr/bin/env python3
"""Apply each RTL mutation to a copy of the tree and require its test to fail.

Every test named in the list is first run on an unchanged copy, where it has
to pass. A mutation whose test still passes has SURVIVED and the run fails.

Usage:
    scripts/mutate.py [--list] [--only NAME]
"""
import argparse
import os
import shutil
import subprocess
import sys

from mutations import MUTATIONS
from simlib import BUILD, JOBS, ROOT, pmap

WORK = os.path.join(BUILD, "mutants")


def command(test):
    kind, *arg = test.split()
    build = ["make", "-s", "-C", "sim", "JOBS=1"]
    if kind == "unit":
        f = {"ras": "predictor", "bpred": "predictor"}.get(arg[0], arg[0])
        return [["python3", "-m", "pytest", "-q", "tb/tests/test_unit_%s.py" % f,
                 "-k", "test_%s" % arg[0], "--rootdir", "tb", "-c", "tb/pytest.ini"]]
    if kind in ("isa", "traps"):
        return [build + ["build-default"],
                ["python3", "scripts/run_tests.py", "--cfg", "default", "--suite", kind]]
    return [build + ["build-" + arg[0]],
            ["python3", "scripts/run_random.py", "--no-cov", "--cfg", arg[0], "--count", arg[1]]]


def run_in_copy(name, test, mut=None):
    """Returns (verdict, first line that says why)."""
    d = os.path.join(WORK, name)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    for sub in ("rtl", "tb", "sim", "scripts", "lint"):
        shutil.copytree(os.path.join(ROOT, sub), os.path.join(d, sub),
                        ignore=shutil.ignore_patterns("__pycache__", "sim_build"))
    if mut:
        p = os.path.join(d, mut["file"])
        s = open(p).read()
        if s.count(mut["find"]) != 1:
            return "BROKEN", f"text found {s.count(mut['find'])} times in {mut['file']}"
        with open(p, "w") as f:
            f.write(s.replace(mut["find"], mut["replace"]))
    env = dict(os.environ, OOO_BUILD=os.path.join(d, "build"), JOBS="1")
    if shutil.which("ccache"):              # most of the simulator is the same every time
        env.update(OBJCACHE="ccache", CCACHE_BASEDIR=d, CCACHE_NOHASHDIR="1")
    cmds = command(test)
    for i, c in enumerate(cmds):
        try:
            r = subprocess.run(c, cwd=d, env=env, capture_output=True, text=True, timeout=1200)
            rc, out = r.returncode, r.stdout + r.stderr
        except subprocess.TimeoutExpired:
            rc, out = 1, "timeout"
        if rc:
            if i < len(cmds) - 1:
                return "BROKEN", "does not build: " + out[-300:]
            # the unit tests build and run in one command
            if "Exiting due to" in out:
                return "BROKEN", "does not build: " + out[-300:]
            lines = [ln.strip() for ln in out.splitlines()]
            why = [ln for ln in lines if "Assertion failed" in ln] or [
                ln for ln in lines if "MISMATCH" in ln or "AssertionError" in ln or "Error: " in ln]
            shutil.rmtree(d, ignore_errors=True)
            return "KILLED", (why[0] if why else out.strip().splitlines()[-1])[:110]
    shutil.rmtree(d, ignore_errors=True)
    return "SURVIVED", ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--only")
    a = ap.parse_args()
    muts = [m for m in MUTATIONS if not a.only or a.only in m["name"]]
    if a.list:
        for m in muts:
            print(f"{m['name']:<30} {m['test']:<20} {m['why']}")
        return 0
    os.environ["JOBS"] = "1"
    base = sorted({m["test"] for m in muts})
    jobs = [("base-%d" % i, t, None) for i, t in enumerate(base)]
    jobs += [(m["name"], m["test"], m) for m in muts]
    res = pmap(lambda j: (j, run_in_copy(*j)), jobs)
    bad = 0
    for (name, test, mut), (v, why) in res:
        ok = v == ("KILLED" if mut else "SURVIVED")
        bad += not ok
        if mut or not ok:
            print(f"{v if mut else 'BASELINE FAILS':<9} {name:<30} {test:<20} {why}")
    n = len(muts)
    print(f"mutations: {n - bad} of {n} killed" if bad <= n else "mutations: baseline is broken")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
