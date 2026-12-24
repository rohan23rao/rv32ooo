"""Puts tb/ on the path; the simulator's own Python inherits it."""
import sys
from pathlib import Path

for p in (Path(__file__).resolve().parent, Path(__file__).resolve().parent / "tests"):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))
