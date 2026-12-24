#!/usr/bin/env bash
# Fetch the test and benchmark sources that are not part of this repo:
# riscv-tests (rv32ui, rv32um, Dhrystone) and CoreMark.
#
# Usage: fetch_tests.sh [install_root]      (default /opt/src)
set -euo pipefail
ROOT="${1:-/opt/src}"
mkdir -p "$ROOT"
get() { [ -d "$ROOT/$2" ] || git clone -q --depth 1 "https://github.com/$1" "$ROOT/$2"; }
get riscv-software-src/riscv-tests riscv-tests
get eembc/coremark coremark
echo "tests ready under $ROOT"
