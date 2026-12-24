#!/bin/bash
# Everything a results commit needs: full regression, mutations, benchmarks,
# synthesis of every block and power. Stops at the first thing that fails.
#   scripts/measure.sh v2
# JOBS limits the test processes, SYNTH_JOBS the synthesis runs side by side.
set -e -o pipefail
cd "$(dirname "$0")/.."
V=$1; R=results/$V
BLOCKS="ooo_top ooo_core rob rename issue_queue execute lsu frontend dcache"
[ -n "$V" ] || { echo "usage: $0 VERSION"; exit 2; }
mkdir -p "$R/synth"

make test 2>&1 | grep -v Verilator
python3 scripts/mutate.py
python3 scripts/bench.py --out "$R/bench.json"
echo $BLOCKS | tr ' ' '\n' | xargs -P "${SYNTH_JOBS:-2}" -I{} \
  python3 syn/oss_synth.py --top {} --pdk asap7 --targets 250 --also-corner ss | grep fmax
for b in $BLOCKS; do cp "syn/out/$b.asap7.tt/summary.json" "$R/synth/$b.json"; done
python3 scripts/power.py --out "$R/power.json"
echo "measured $V"
