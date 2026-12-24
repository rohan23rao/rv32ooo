"""Compile programs and run them on the simulator. Shared by the test,
benchmark and mutation scripts."""
import concurrent.futures as cf
import os
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.environ.get("OOO_BUILD", os.path.join(ROOT, "build"))
PROG = os.path.join(ROOT, "tb", "programs")
SRC = os.environ.get("OOO_SRC", "/opt/src")          # fetch_tests.sh
CC = os.environ.get("RISCV_CC", "riscv64-unknown-elf-gcc")
JOBS = int(os.environ.get("JOBS", os.cpu_count() or 1))

ARCH = ["-march=rv32im_zicsr", "-mabi=ilp32", "-nostdlib", "-nostartfiles",
        "-static", "-mcmodel=medany", "-I", os.path.join(PROG, "env"),
        "-T", os.path.join(PROG, "env", "link.ld"), "-Wl,--no-warn-rwx-segments"]


def compile_elf(out, srcs, flags=()):
    os.makedirs(os.path.dirname(out), exist_ok=True)
    r = subprocess.run([CC, *ARCH, *flags, *srcs, "-o", out, "-lgcc"],
                       capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"cannot build {out}:\n{r.stderr[-3000:]}")
    return out


def simulator(cfg):
    return os.path.join(BUILD, cfg, "Vooo_tb")


def run(cfg, elf, **opts):
    """Returns (passed, output)."""
    cmd = [simulator(cfg), "--elf", elf]
    for k, v in opts.items():
        cmd += ["--" + k.replace("_", "-"), str(v)]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    except subprocess.TimeoutExpired:
        return False, "timeout"
    return r.returncode == 0, r.stdout + r.stderr


def pmap(fn, items):
    with cf.ThreadPoolExecutor(JOBS) as ex:
        return list(ex.map(fn, items))
