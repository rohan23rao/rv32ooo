# Status

## Done

- RTL, five measured versions: v1 correct, v2 timing, v3 load latency, v4 power, v5 the
  change that came out of the layout.
- For every version: riscv-tests and trap programs on three configurations, 1,000
  random programs on each, coverage, mutations, IPC, synthesis, power. All green. Spike
  compares every retired instruction in every run.
- Free list, rename and the address compare proved on small configurations.
- Layout of the core without caches, routed without violations: v1, v4, and v5 with
  two floorplans. v1 meets its target of 1.70 ns.
- README, results, layout, microarchitecture, recovery, verification.

## Not done, and why

- riscv-formal: not run. It needs an RVFI port the core does not have.
- Caches in the layout: there are no SRAM macros for ASAP7 in the flow. The core was laid
  out without them.
- Slow corner after layout: typical corner only. Synthesis has both.
- Positive slack for v4 and v5: they were asked for 1.20 ns and do not reach it. At 1.25 ns v5 would close
  between registers.
- Equivalence of netlist and RTL: replayed on four programs, not proved.
- The bring-up was not seven separate green steps. I wrote the whole core and brought it
  up at once, directed tests first, then random programs. `IN_ORDER_ISSUE` is kept.
- 24 mutations were run on v1 and v2, 26 from v3 on.
- The version tags are not on GitHub: the push of tags was refused from the machine this
  was built on. `main` is there. The commit of each version is in
  [results.md](results.md). `git push --tags` from a clone that has them, or tag those
  commits again.

## Open ideas

- Speculative wakeup of load consumers, see *What limits it now* in the README.
- Clock gates for the 1,323 flops that still run free, 512 of them predictor counters.
- Other region shapes in the floorplan; only one was tried.

## Reproduce

Tools: Verilator, Spike, RISC-V GCC, sv2v, yosys, OpenSTA, SymbiYosys,
OpenROAD-flow-scripts, the merged ASAP7 Liberty from `syn/fetch_pdk.sh asap7`.

    scripts/fetch_tests.sh        riscv-tests and CoreMark, not in the repo
    make lint                     no warnings
    make quick                    about 3 minutes, before each RTL commit
    make test                     1,000 random programs per configuration
    make mutate                   26 of 26 killed
    make formal                   about 40 to 75 minutes, nearly all of it rename
    scripts/measure.sh v5         test, mutate, bench, synthesis, power into results/v5
    scripts/report.py --plots     every table and plot in the docs

Layout, about two hours for each run on two cores:

    python3 syn/oss_synth.py --top ooo_core --pdk asap7 --targets 250 --routable
    cd pnr && python3 run.py --name v5_default --period 1200 --io-latency 360 \
        --netlist ../syn/out/ooo_core.asap7.tt/best/netlist.v
    python3 collect.py --name v5_default --period 1200 --out ../results/v5/layout_default.json
