# Results

Everything here is read from `results/v1` to `v5` by `scripts/report.py`, which
prints the tables and draws the plots. One directory per version: `bench.json`
from simulation, `synth/*.json` from synthesis, `power.json` from the netlist
replay, `layout_*.json` from place and route. `scripts/measure.sh vN` makes all
but the layout.

## How the numbers are produced

**Cycles.** The programs run on the RTL with both caches. Counting
starts after a program has set up its data. Memory answers 20 cycles after a request, then one 8-byte beat per
cycle. The programs are compiled with gcc -O2 for rv32im and are the same for
every version.

| program | what it is |
|---|---|
| dhrystone | from riscv-tests, 500 runs |
| coremark | EEMBC CoreMark, 2,000-byte data, reduced iterations. Not a valid CoreMark score |
| chase | pointer chase through an 8 KB list in random order, twice the D-cache, with a little independent work |
| loop | `y = 3x + y` and a sum over 256 elements, 40 times; everything hits and the branch is predictable |
| branchy | two branches per iteration on random bits |
| matmul | 16 x 16 integer matrix multiply, 6 times |

The in-order numbers are the same core with `IN_ORDER_ISSUE`: same width, same
caches, same predictor. Only the order of issue differs.

**Latency.** Chains of dependent operations, 64 long for the ALU, multiplies and
loads, timed with `mcycle` on the core. An empty chain is
subtracted; the fraction that is left is the chain starting up. The mispredict number is a
loop with a branch on a random bit against the same loop with a constant one: extra
cycles over extra mispredicts.

**Clock period.** yosys and abc, timed with OpenSTA. The period is the
smallest one that meets timing, found by bisection on the mapped netlist.

- Clock uncertainty is 5% of the period plus 5 ps.
- Ports that are registered on the other side get 25% of the period on inputs and
  15% on outputs, all others 40% each way. These are the budgets I used in my
  other project, so the two can be compared.
- The slow corner (0.63 V, 100 C) is timed on the netlist that was best at the
  typical one (0.70 V, 25 C).
- The clock of a version is `core with caches`. Blocks on their own are pessimistic
  when a path crosses their ports: `execute` shows 1.9 ns because its result
  buses are outputs with 40% of the cycle taken away. The rows are useful for
  comparing versions of a block.

**SRAMs** are black boxes: 200 ps clock to data, 50 ps setup. That is an
assumption, there is no memory compiler for this library.

**Power.** The program runs on the RTL and the pins of the core with caches are
recorded. The mapped netlist is simulated with the same inputs, every output is
compared with the RTL in every cycle, and the simulator counts how often each net
switches over the measured region. OpenSTA turns that into power at the period
of that version.

## What the numbers are not

- ASAP7 is a predictive library, not a foundry process. Nothing here was signed
  off for or made in silicon.
- Synthesis has no wires and an ideal clock. [layout.md](layout.md) shows what
  they change.
- Two runs of nearly the same RTL differ by about 5% in period.
- Power leaves out glitches (the simulation has no delays), the clock tree, wires
  and the SRAMs. The share of the clock is higher in reality.
- Memory with a fixed latency is kinder than a real one.

## Summary

|  | clock, ns | clock, MHz | IPC, CoreMark | IPC, Dhrystone | M instr / s, CoreMark | M instr / s, Dhrystone | pJ / instr, CoreMark | cells | flops |
|---|---|---|---|---|---|---|---|---|---|
| **v5** | 1.12 | 893 | 0.98 | 0.84 | 871 | 754 | 7.2 | 87,284 | 16,665 |
| **v4** | 1.15 | 873 | 0.98 | 0.84 | 852 | 737 | 7.2 | 87,199 | 16,665 |
| **v3** | 1.15 | 869 | 0.98 | 0.84 | 847 | 734 | 23.5 | 106,720 | 16,601 |
| **v2** | 1.17 | 851 | 0.93 | 0.83 | 789 | 705 | 24.5 | 105,269 | 16,601 |
| **v1** | 1.54 | 650 | 0.97 | 0.85 | 632 | 552 | 23.2 | 105,381 | 16,361 |

## IPC, out of order / in-order issue

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| **v5** | 0.84 / 0.70 | 0.98 / 0.74 | 0.50 / 0.47 | 1.25 / 1.13 | 0.79 / 0.78 | 1.55 / 0.76 |
| **v4** | 0.84 / 0.70 | 0.98 / 0.74 | 0.50 / 0.47 | 1.25 / 1.13 | 0.79 / 0.78 | 1.55 / 0.76 |
| **v3** | 0.84 / 0.70 | 0.98 / 0.74 | 0.50 / 0.47 | 1.25 / 1.13 | 0.79 / 0.78 | 1.55 / 0.76 |
| **v2** | 0.83 / 0.63 | 0.93 / 0.68 | 0.48 / 0.45 | 1.25 / 0.94 | 0.79 / 0.78 | 1.55 / 0.69 |
| **v1** | 0.85 / 0.64 | 0.97 / 0.71 | 0.48 / 0.46 | 1.25 / 1.11 | 0.83 / 0.83 | 1.58 / 0.76 |

## Million instructions per second, out of order

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| **v5** | 754 | 871 | 447 | 1,117 | 707 | 1,389 |
| **v4** | 737 | 852 | 437 | 1,092 | 692 | 1,358 |
| **v3** | 734 | 847 | 435 | 1,087 | 688 | 1,351 |
| **v2** | 705 | 789 | 409 | 1,064 | 674 | 1,324 |
| **v1** | 552 | 632 | 312 | 812 | 539 | 1,024 |

## Latency, cycles

|  | v1 | v2 | v3 | v4 | v5 |
|---|---|---|---|---|---|
| ALU to ALU | 1.1 | 1.1 | 1.1 | 1.1 | 1.1 |
| load to use, hit | 5.0 | 5.0 | 4.0 | 4.0 | 4.0 |
| store, load it back, store it again | 7.6 | 7.6 | 5.1 | 5.1 | 5.1 |
| multiply | 3.1 | 3.1 | 3.1 | 3.1 | 3.1 |
| divide | 38.2 | 40.1 | 40.1 | 40.1 | 40.1 |
| mispredict | 9.4 | 10.7 | 10.7 | 10.7 | 10.7 |

## Clock period by block, ns, typical corner

|  | v1 | v2 | v3 | v4 | v5 |
|---|---|---|---|---|---|
| rename | 1.36 | 1.04 | 1.04 | 1.25 | 1.25 |
| issue queue | 1.25 | 1.10 | 1.10 | 0.99 | 0.99 |
| execute, registers | 1.81 | 1.87 | 1.87 | 1.71 | 1.86 |
| load/store queues | 0.98 | 1.06 | 1.44 | 1.36 | 1.36 |
| ROB | 1.05 | 1.04 | 1.04 | 1.05 | 1.05 |
| front end | 2.05 | 1.26 | 1.26 | 1.25 | 1.25 |
| D-cache control | 0.93 | 0.93 | 0.93 | 0.77 | 0.77 |
| core without caches | 2.25 | 1.22 | 1.96 | 1.85 | 1.85 |
| core with caches | 1.54 | 1.17 | 1.15 | 1.15 | 1.12 |

## Clock period by block, ns, slow corner

|  | v1 | v2 | v3 | v4 | v5 |
|---|---|---|---|---|---|
| rename | 2.04 | 1.57 | 1.57 | 1.88 | 1.88 |
| issue queue | 1.88 | 1.67 | 1.67 | 1.50 | 1.50 |
| execute, registers | 2.73 | 2.79 | 2.79 | 2.56 | 2.79 |
| load/store queues | 1.47 | 1.59 | 2.16 | 2.04 | 2.04 |
| ROB | 1.59 | 1.58 | 1.58 | 1.58 | 1.58 |
| front end | 3.07 | 1.91 | 1.90 | 1.89 | 1.89 |
| D-cache control | 1.21 | 1.21 | 1.21 | 1.05 | 1.05 |
| core without caches | 3.38 | 1.83 | 2.93 | 2.79 | 2.79 |
| core with caches | 2.33 | 1.77 | 1.73 | 1.73 | 1.68 |

## Cells by block

|  | v1 | v2 | v3 | v4 | v5 |
|---|---|---|---|---|---|
| rename | 10,457 | 10,438 | 10,438 | 8,670 | 8,670 |
| issue queue | 17,064 | 17,225 | 17,225 | 15,718 | 15,718 |
| execute, registers | 34,989 | 35,221 | 35,221 | 29,193 | 29,052 |
| load/store queues | 7,086 | 6,956 | 8,293 | 6,298 | 6,298 |
| ROB | 11,107 | 11,357 | 11,357 | 8,655 | 8,655 |
| front end | 24,189 | 24,725 | 24,717 | 16,108 | 16,108 |
| D-cache control | 2,827 | 2,827 | 2,827 | 2,462 | 2,462 |
| core without caches | 102,698 | 100,690 | 103,757 | 84,180 | 84,218 |
| core with caches | 105,381 | 105,269 | 106,720 | 87,199 | 87,284 |

## What the commit stage did, percent of cycles, v1

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| retiring | 50.9 | 57.4 | 24.0 | 87.4 | 64.0 | 92.8 |
| waiting on a load | 37.8 | 27.2 | 76.0 | 12.5 | 0.0 | 3.9 |
| multiply or divide | 4.3 | 0.9 | 0.0 | 0.0 | 0.0 | 2.6 |
| other instruction not done | 3.2 | 7.5 | 0.0 | 0.0 | 17.9 | 0.3 |
| mispredict recovery | 1.7 | 5.3 | 0.0 | 0.0 | 18.0 | 0.3 |
| waiting on a store | 1.8 | 0.3 | 0.0 | 0.0 | 0.0 | 0.0 |
| front end empty | 0.2 | 1.4 | 0.0 | 0.0 | 0.1 | 0.0 |

## What the commit stage did, percent of cycles, v2

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| retiring | 54.4 | 54.5 | 24.0 | 87.4 | 57.2 | 90.3 |
| waiting on a load | 32.0 | 22.8 | 76.0 | 12.5 | 0.0 | 3.8 |
| multiply or divide | 4.2 | 1.0 | 0.0 | 0.0 | 0.0 | 2.6 |
| other instruction not done | 6.3 | 14.3 | 0.0 | 0.0 | 25.6 | 1.6 |
| mispredict recovery | 1.4 | 5.7 | 0.0 | 0.0 | 17.1 | 0.3 |
| waiting on a store | 1.6 | 0.5 | 0.0 | 0.0 | 0.0 | 1.3 |
| front end empty | 0.2 | 1.2 | 0.0 | 0.0 | 0.1 | 0.0 |

## What the commit stage did, percent of cycles, v3

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| retiring | 55.1 | 57.6 | 25.0 | 87.4 | 57.2 | 90.3 |
| waiting on a load | 31.1 | 18.6 | 75.0 | 12.5 | 0.0 | 2.5 |
| multiply or divide | 4.1 | 1.1 | 0.0 | 0.0 | 0.0 | 2.6 |
| other instruction not done | 6.2 | 14.8 | 0.0 | 0.0 | 25.6 | 1.6 |
| mispredict recovery | 1.4 | 6.0 | 0.0 | 0.0 | 17.1 | 0.3 |
| waiting on a store | 1.8 | 0.5 | 0.0 | 0.0 | 0.0 | 2.6 |
| front end empty | 0.2 | 1.3 | 0.0 | 0.0 | 0.1 | 0.0 |

## What the commit stage did, percent of cycles, v4

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| retiring | 55.1 | 57.6 | 25.0 | 87.4 | 57.2 | 90.3 |
| waiting on a load | 31.1 | 18.6 | 75.0 | 12.5 | 0.0 | 2.5 |
| multiply or divide | 4.1 | 1.1 | 0.0 | 0.0 | 0.0 | 2.6 |
| other instruction not done | 6.2 | 14.8 | 0.0 | 0.0 | 25.6 | 1.6 |
| mispredict recovery | 1.4 | 6.0 | 0.0 | 0.0 | 17.1 | 0.3 |
| waiting on a store | 1.8 | 0.5 | 0.0 | 0.0 | 0.0 | 2.6 |
| front end empty | 0.2 | 1.3 | 0.0 | 0.0 | 0.1 | 0.0 |

## What the commit stage did, percent of cycles, v5

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| retiring | 55.1 | 57.6 | 25.0 | 87.4 | 57.2 | 90.3 |
| waiting on a load | 31.1 | 18.6 | 75.0 | 12.5 | 0.0 | 2.5 |
| multiply or divide | 4.1 | 1.1 | 0.0 | 0.0 | 0.0 | 2.6 |
| other instruction not done | 6.2 | 14.8 | 0.0 | 0.0 | 25.6 | 1.6 |
| mispredict recovery | 1.4 | 6.0 | 0.0 | 0.0 | 17.1 | 0.3 |
| waiting on a store | 1.8 | 0.5 | 0.0 | 0.0 | 0.0 | 2.6 |
| front end empty | 0.2 | 1.3 | 0.0 | 0.0 | 0.1 | 0.0 |

## What dispatch did, percent of cycles, v1

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| two sent | 40.2 | 47.8 | 20.0 | 37.9 | 56.2 | 69.1 |
| one sent | 12.8 | 13.9 | 5.3 | 24.7 | 19.7 | 25.2 |
| front end empty | 6.1 | 2.9 | 0.1 | 0.0 | 0.1 | 0.1 |
| mispredict recovery | 3.7 | 10.0 | 0.0 | 0.3 | 23.9 | 5.7 |
| ROB full | 4.3 | 1.0 | 74.6 | 12.3 | 0.0 | 0.0 |
| issue queue full | 0.0 | 6.3 | 0.0 | 24.7 | 0.0 | 0.0 |
| load/store queue full | 16.2 | 0.5 | 0.0 | 0.0 | 0.0 | 0.0 |
| no checkpoint | 16.7 | 17.6 | 0.0 | 0.0 | 0.0 | 0.0 |
| CSR alone | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

## What dispatch did, percent of cycles, v2

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| two sent | 37.8 | 45.7 | 20.0 | 37.9 | 57.2 | 69.5 |
| one sent | 12.4 | 14.6 | 5.3 | 24.7 | 19.6 | 24.8 |
| front end empty | 9.5 | 3.2 | 0.0 | 0.0 | 0.2 | 0.1 |
| mispredict recovery | 3.0 | 9.7 | 0.0 | 0.3 | 22.8 | 5.6 |
| ROB full | 3.0 | 1.0 | 74.6 | 0.0 | 0.0 | 0.0 |
| issue queue full | 0.0 | 7.4 | 0.0 | 37.0 | 0.0 | 0.0 |
| load/store queue full | 15.1 | 0.4 | 0.0 | 0.0 | 0.0 | 0.0 |
| no checkpoint | 19.2 | 18.1 | 0.0 | 0.0 | 0.2 | 0.0 |
| CSR alone | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

## What dispatch did, percent of cycles, v3

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| two sent | 38.9 | 48.2 | 20.8 | 37.9 | 57.2 | 69.5 |
| one sent | 11.7 | 15.0 | 5.5 | 24.7 | 19.6 | 24.8 |
| front end empty | 9.7 | 3.3 | 0.1 | 0.0 | 0.2 | 0.1 |
| mispredict recovery | 3.1 | 10.1 | 0.0 | 0.3 | 22.8 | 5.6 |
| ROB full | 2.6 | 0.8 | 73.6 | 0.0 | 0.0 | 0.0 |
| issue queue full | 0.0 | 6.8 | 0.0 | 37.0 | 0.0 | 0.0 |
| load/store queue full | 15.4 | 0.3 | 0.0 | 0.0 | 0.0 | 0.0 |
| no checkpoint | 18.7 | 15.4 | 0.0 | 0.0 | 0.2 | 0.0 |
| CSR alone | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

## What dispatch did, percent of cycles, v4

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| two sent | 38.9 | 48.2 | 20.8 | 37.9 | 57.2 | 69.5 |
| one sent | 11.7 | 15.0 | 5.5 | 24.7 | 19.6 | 24.8 |
| front end empty | 9.7 | 3.3 | 0.1 | 0.0 | 0.2 | 0.1 |
| mispredict recovery | 3.1 | 10.1 | 0.0 | 0.3 | 22.8 | 5.6 |
| ROB full | 2.6 | 0.8 | 73.6 | 0.0 | 0.0 | 0.0 |
| issue queue full | 0.0 | 6.8 | 0.0 | 37.0 | 0.0 | 0.0 |
| load/store queue full | 15.4 | 0.3 | 0.0 | 0.0 | 0.0 | 0.0 |
| no checkpoint | 18.7 | 15.4 | 0.0 | 0.0 | 0.2 | 0.0 |
| CSR alone | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

## What dispatch did, percent of cycles, v5

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| two sent | 38.9 | 48.2 | 20.8 | 37.9 | 57.2 | 69.5 |
| one sent | 11.7 | 15.0 | 5.5 | 24.7 | 19.6 | 24.8 |
| front end empty | 9.7 | 3.3 | 0.1 | 0.0 | 0.2 | 0.1 |
| mispredict recovery | 3.1 | 10.1 | 0.0 | 0.3 | 22.8 | 5.6 |
| ROB full | 2.6 | 0.8 | 73.6 | 0.0 | 0.0 | 0.0 |
| issue queue full | 0.0 | 6.8 | 0.0 | 37.0 | 0.0 | 0.0 |
| load/store queue full | 15.4 | 0.3 | 0.0 | 0.0 | 0.0 | 0.0 |
| no checkpoint | 18.7 | 15.4 | 0.0 | 0.0 | 0.2 | 0.0 |
| CSR alone | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

## Power and energy at each version's own clock

|  | program | mW | flops, mW | gates, mW | clock gates, mW | pJ / instr | nets annotated, % | replay against RTL |
|---|---|---|---|---|---|---|---|---|
| **v5** | dhrystone | 5.61 | 3.68 | 1.54 | 0.39 | 7.4 | 99.95 | 348243 cycles compared, 0 differ |
| **v5** | coremark | 6.25 | 4.01 | 1.80 | 0.44 | 7.2 | 99.95 | 338658 cycles compared, 0 differ |
| **v5** | matmul | 8.46 | 5.19 | 2.70 | 0.56 | 6.1 | 99.95 | 124140 cycles compared, 0 differ |
| **v5** | branchy | 7.65 | 4.69 | 2.49 | 0.47 | 10.8 | 99.95 | 141664 cycles compared, 0 differ |
| **v4** | dhrystone | 5.51 | 3.63 | 1.50 | 0.38 | 7.5 | 99.95 | 348243 cycles compared, 0 differ |
| **v4** | coremark | 6.14 | 3.96 | 1.76 | 0.43 | 7.2 | 99.95 | 338658 cycles compared, 0 differ |
| **v4** | matmul | 8.31 | 5.12 | 2.64 | 0.55 | 6.1 | 99.95 | 124140 cycles compared, 0 differ |
| **v4** | branchy | 7.49 | 4.61 | 2.42 | 0.46 | 10.8 | 99.95 | 141664 cycles compared, 0 differ |
| **v3** | dhrystone | 19.77 | 17.93 | 1.85 | 0.00 | 27.0 | 99.96 | 348243 cycles compared, 0 differ |
| **v3** | coremark | 19.89 | 17.79 | 2.10 | 0.00 | 23.5 | 99.96 | 338658 cycles compared, 0 differ |
| **v3** | matmul | 21.66 | 18.66 | 3.00 | 0.00 | 16.0 | 99.96 | 124140 cycles compared, 0 differ |
| **v3** | branchy | 21.62 | 18.43 | 3.20 | 0.00 | 31.4 | 99.96 | 141664 cycles compared, 0 differ |
| **v2** | dhrystone | 19.21 | 17.55 | 1.66 | 0.00 | 27.3 | 99.96 | 354775 cycles compared, 0 differ |
| **v2** | coremark | 19.27 | 17.39 | 1.88 | 0.00 | 24.5 | 99.96 | 356082 cycles compared, 0 differ |
| **v2** | matmul | 21.07 | 18.27 | 2.79 | 0.00 | 15.9 | 99.96 | 124140 cycles compared, 0 differ |
| **v2** | branchy | 21.11 | 18.05 | 3.06 | 0.00 | 31.3 | 99.96 | 141664 cycles compared, 0 differ |
| **v1** | dhrystone | 14.53 | 13.17 | 1.36 | 0.00 | 26.3 | 99.96 | 346132 cycles compared, 0 differ |
| **v1** | coremark | 14.60 | 13.06 | 1.55 | 0.00 | 23.2 | 99.96 | 339910 cycles compared, 0 differ |
| **v1** | matmul | 15.93 | 13.68 | 2.25 | 0.00 | 15.5 | 99.96 | 122415 cycles compared, 0 differ |
| **v1** | branchy | 15.84 | 13.46 | 2.39 | 0.00 | 29.4 | 99.96 | 135089 cycles compared, 0 differ |

## Power by block, mW, CoreMark, v5

|  | flops | clock gates | gates | sum |
|---|---|---|---|---|
| frontend | 0.87 | 0.13 | 0.40 | 1.39 |
| issue | 0.76 | 0.07 | 0.41 | 1.24 |
| execute | 0.51 | 0.09 | 0.20 | 0.81 |
| predictor | 0.61 | 0.02 | 0.08 | 0.72 |
| rename | 0.25 | 0.05 | 0.23 | 0.52 |
| rob | 0.28 | 0.02 | 0.21 | 0.51 |
| lsu | 0.34 | 0.03 | 0.08 | 0.45 |
| regfile | 0.10 | 0.01 | 0.14 | 0.26 |
| dcache | 0.18 | 0.00 | 0.02 | 0.21 |
| csr | 0.08 | 0.01 | 0.01 | 0.10 |
| icache | 0.04 | 0.00 | 0.02 | 0.05 |

## IPC of v2 with other structure sizes

|  | dhrystone | coremark | chase | loop | branchy | matmul |
|---|---|---|---|---|---|---|
| base | 0.83 | 0.93 | 0.48 | 1.25 | 0.79 | 1.55 |
| 2 checkpoints | 0.74 | 0.82 | 0.48 | 1.25 | 0.75 | 1.55 |
| 8 checkpoints | 0.84 | 0.94 | 0.48 | 1.25 | 0.79 | 1.55 |
| ROB 64, 96 registers | 0.83 | 0.93 | 0.48 | 1.25 | 0.79 | 1.55 |
| IQ 8 | 0.83 | 0.89 | 0.48 | 1.25 | 0.79 | 1.43 |
| IQ 32 | 0.83 | 0.93 | 0.48 | 1.25 | 0.79 | 1.55 |
| LQ 16, SQ 16 | 0.85 | 0.93 | 0.48 | 1.25 | 0.79 | 1.55 |

## Steps to v4

|  | clock, ns | cells | area, um2 | matmul, pJ / instr | branchy, pJ / instr |
|---|---|---|---|---|---|
| v3, no gates | 1.15 | 106,720 | 13,238 | 16.03 | 31.42 |
| v3 RTL, clock gates for enables already there | 1.11 | 87,734 | 11,913 | 7.23 | 14.21 |
| v4: enables added in the RTL | 1.15 | 87,199 | 11,906 | 6.12 | 10.83 |
| tried on v4: no tag compare in ready or empty entries | 1.11 | 87,648 | 11,949 | 6.09 | 10.83 |
| tried on v4: gates for groups of 2 flops, not 4 | 1.16 | 86,160 | 11,929 | 5.75 | 10.16 |

## Versions

| version | commit | |
|---|---|---|
| v1 | `7c48bfd` | correct and measured |
| v2 | `2a8115c` | timing |
| v3 | `7d8c87f` | load latency |
| v4 | `ef3feb8` | power |
| v5 | `a74c4d9` | what the layout said |

A version is measured at the commit before its results.
