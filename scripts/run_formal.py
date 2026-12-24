#!/usr/bin/env python3
"""Run the formal proofs in formal/ with SymbiYosys, side by side.

--mutants breaks the rename RTL in the ways listed in mutations.py and checks
that the same properties fail, so the proof is not empty. --quick leaves out
the 40-minute induction of the whole rename stage.
"""
import os
import re
import shutil
import subprocess
import sys

from mutations import MUTATIONS
from simlib import BUILD, ROOT, pmap

OUT = os.path.join(BUILD, "formal")
TASKS = [("sum_eq", None), ("free_list", None), ("rename", "cover"), ("rename", "prove")]


def sby(tree, name, task, out):
    r = subprocess.run(["sby", "-f", "-d", out, name + ".sby"] + ([task] if task else []),
                       cwd=os.path.join(tree, "formal"), capture_output=True, text=True)
    m = re.search(r"DONE \((\w+)", r.stdout)
    t = re.search(r"Elapsed clock time.*?: (\S+)", r.stdout)
    f = re.search(r"failed assertion \S+?\.(\S+) ", r.stdout)
    return (m.group(1) if m else "no result", t.group(1) if t else "?",
            f.group(1) if f else "")


def one(t):
    name, task = t
    label = " ".join(x for x in t if x)
    return label, *sby(ROOT, name, task, os.path.join(OUT, label.replace(" ", "_")))


def mutant(m):
    tree = os.path.join(OUT, "mutants", m["name"])
    shutil.rmtree(tree, ignore_errors=True)
    for d in ("rtl", "formal"):
        shutil.copytree(os.path.join(ROOT, d), os.path.join(tree, d))
    p = os.path.join(tree, m["file"])
    s = open(p).read()
    if s.count(m["find"]) != 1:
        raise SystemExit(f"{m['name']}: the text to change is not there exactly once")
    open(p, "w").write(s.replace(m["find"], m["replace"]))
    return m["name"], *sby(tree, "rename", "bmc", os.path.join(tree, "out"))


def main():
    os.makedirs(OUT, exist_ok=True)
    bad = 0
    if "--mutants" in sys.argv:
        ms = [m for m in MUTATIONS if m["file"].startswith("rtl/rename/")]
        for name, res, secs, prop in pmap(mutant, ms):
            bad += res != "FAIL"
            print(f"formal, {name}: {'fails as it should, ' + prop if res == 'FAIL' else 'NOT CAUGHT: ' + res}"
                  f" ({secs})")
        return 1 if bad else 0
    tasks = [t for t in TASKS if not ("--quick" in sys.argv and t == ("rename", "prove"))]
    for name, res, secs, prop in pmap(one, tasks):
        bad += res != "PASS"
        print(f"formal, {name}: {res} {prop} ({secs})")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
