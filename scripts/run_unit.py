#!/usr/bin/env python3
"""Run the cocotb unit tests, one process per file."""
import glob
import os
import subprocess
import sys

from simlib import ROOT, pmap


def one(f):
    r = subprocess.run([sys.executable, "-m", "pytest", "-q", "--no-header",
                        "-p", "no:cacheprovider", f],
                       cwd=os.path.join(ROOT, "tb"), capture_output=True, text=True)
    return f, r.returncode, r.stdout


def main():
    files = sorted(glob.glob(os.path.join(ROOT, "tb", "tests", "test_*.py")))
    bad = 0
    for f, rc, out in pmap(one, files):
        if rc:
            bad += 1
            print("FAIL", os.path.basename(f))
            print("\n".join(ln for ln in out.splitlines() if "Error" in ln)[:2000])
    print(f"unit: {len(files) - bad} of {len(files)} files passed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
