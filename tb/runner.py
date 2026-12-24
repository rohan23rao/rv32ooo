"""Builds one module with Verilator and runs the cocotb tests of one file."""
import hashlib
import os
from pathlib import Path

from cocotb_tools.runner import get_runner

TB = Path(__file__).resolve().parent
ROOT = TB.parent
RTL = ROOT / "rtl"
BUILD = Path(os.environ.get("OOO_BUILD", ROOT / "build")) / "unit"
VERILATOR = Path("/opt/tools/oss-cad-suite/bin")
if VERILATOR.is_dir():
    os.environ["PATH"] = f"{VERILATOR}:{os.environ['PATH']}"


def run(top, test_module, sources, defines=None):
    """sources are paths under rtl/, the package is added in front."""
    defines = defines or {}
    key = hashlib.sha1(repr(sorted(defines.items())).encode()).hexdigest()[:6]
    build = BUILD / f"{top}_{key}"
    r = get_runner("verilator")
    r.build(
        sources=[str(RTL / "pkg/ooo_pkg.sv")] + [str(RTL / s) for s in sources],
        hdl_toplevel=top, defines=defines, build_dir=str(build), always=True,
        build_args=["--timing", "--assert", "-Wno-fatal", "-Wno-lint", "-Wno-style"],
        log_file=str(build) + ".log")
    res = r.test(hdl_toplevel=top, test_module=test_module, build_dir=str(build),
                 results_xml=str(build / "results.xml"),
                 seed=int(os.environ.get("SEED", "1")))
    import xml.etree.ElementTree as ET
    bad = [c.get("name") for c in ET.parse(res).iter("testcase")
           if c.find("failure") is not None or c.find("error") is not None]
    assert not bad, f"{top}: failed {bad}"
