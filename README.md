# rv32_ooo

A 2-wide out-of-order RISC-V core: RV32IM, machine mode, precise exceptions.
Register renaming, a 32-entry reorder buffer, a 16-entry issue queue, load and
store queues with forwarding, and branch checkpoints. SystemVerilog, from RTL
to a routed layout.

I built it to understand every structure in an out-of-order core well enough
to change it when a timing, power or layout report says so.

![architecture](docs/img/arch.png)

Simulated with Verilator, with Spike checking every retired instruction.
Synthesized with yosys and abc and timed with OpenSTA on ASAP7 (7 nm
predictive). Placed and routed with OpenROAD-flow-scripts on the same library.
Interrupts, virtual memory, compressed instructions, floating point, atomics
and a second core are left out on purpose.

## Results

|  | clock, ns | clock, MHz | IPC, CoreMark | IPC, Dhrystone | M instr / s, CoreMark | M instr / s, Dhrystone | pJ / instr, CoreMark | cells | flops |
|---|---|---|---|---|---|---|---|---|---|
| **v5** | 1.12 | 893 | 0.98 | 0.84 | 871 | 754 | 7.2 | 87,284 | 16,665 |
| **v4** | 1.15 | 873 | 0.98 | 0.84 | 852 | 737 | 7.2 | 87,199 | 16,665 |
| **v3** | 1.15 | 869 | 0.98 | 0.84 | 847 | 734 | 23.5 | 106,720 | 16,601 |
| **v2** | 1.17 | 851 | 0.93 | 0.83 | 789 | 705 | 24.5 | 105,269 | 16,601 |
| **v1** | 1.54 | 650 | 0.97 | 0.85 | 632 | 552 | 23.2 | 105,381 | 16,361 |

- **clock**: smallest period that meets timing after synthesis, core with both
  caches, ASAP7 typical corner. No wires. The layout numbers are further down.
- **IPC**: instructions per cycle, with 20 cycles to memory.
- **M instr / s**: IPC times clock, in millions.
- **pJ / instr**: energy per instruction, from the netlist with the switching
  activity of the program. No clock tree, no SRAM.
- **cells, flops**: core and cache control, without the SRAM arrays.

![speed](docs/img/speed.png)

![energy](docs/img/energy.png)

![ipc](docs/img/ipc.png)

Two synthesis runs of nearly the same RTL differ by about 5%, so clock
differences below that mean nothing. IPC is exact. How all of this is measured
is in [docs/results.md](docs/results.md).

## Layout

The core without its caches, placed and routed on ASAP7 with no design rule
violations left: 0.17 mm a side, 86,000 cells, 0.70 m of wire. With extracted wires and
the real clock tree the slowest path between registers takes 1.25 ns (800 MHz,
typical corner).

![layout](docs/img/layout.png)

The black line is the slowest path: an ALU result that leaves the adder, crosses the
register file and becomes the next operand. I also tried a floorplan of my own, with the
issue queue, the register file and the ALUs in fixed regions side by side. It lost to
the placer: 8% more wire and 1.34 ns. Why, the comparison with synthesis, and what I
changed in the RTL because of the layout are in [docs/layout.md](docs/layout.md).

These are open-source tools and a predictive process. There was no foundry signoff and
it was not taped out.

## Iterations

Newest first. Each one started from what the reports of the one before said.

### v5: what the layout said

**What the reports said.** In the first layout of v4 the slowest path was in the
divider, not in the front end as after synthesis. Its gates and wires
fit in the period. The clock did not: it reached the quotient register 69 ps
later than the remainder register next to it, and the loop between the two lost
all of that. The quotient had a clock gate from v4 and the remainder had none,
because clearing it at the start of a divide became a synchronous reset, and the
tool gives a register like that no gate. Synthesis sees an ideal clock and cannot
show this.

**What changed.** The remainder is cleared by masking its input, so both registers
have the same enable and hang on the same gate. Five lines.

**Result.** After the clock tree, with the same flow and target, the skew inside the
divider went from 69 to 0 ps, the worst slack from -75 to -36 ps and
the total negative slack from -4,526 to -1,671 ps. Routed, the
worst slack goes from -68 to -43 ps, 1.27 to 1.25 ns. That is 2%, inside the noise: once
the divider is out of the way, the next path is not far behind. The slowest path is now
an ALU result going around the bypass into the next add, the loop that should
limit this core.

**Cost.** None that I can measure: IPC is the same, and so are clock after
synthesis and power within noise.

**What went wrong on the way.** Three things, all in my own flow. The first
layout of v1 was stuck at 40,000 violations, until I left out the small cells the
platform warns about and gave it more room. My synthesis script put data buffers on
the gated clocks. And the ports did not know about the delay of the clock tree, so the tool
added 14,763 buffers to fix hold violations that did not exist; with the
constraint fixed v1 needs none. Details in [docs/layout.md](docs/layout.md).

### v4: power

**What the reports said.** Before this version, 85 to 91% of the power was in
flops, and nearly all of that was the clock pin: 16,601 flops clocked in every
cycle, most of them holding a value that did not change. The logic between
them was the smaller part.

**What changed.**

- Flops with a common enable share a clock gate, from four flops up. yosys
  puts them in; there is no clock logic in the RTL.
- That only works where there is an enable. The operand and pipeline registers
  took a new value every cycle, valid or not. Now they hold when there is
  nothing for them.
- The multiplier has its own operand registers, so it does not switch with
  every add.
- Map table entries, branch results and the upper halves of the counters are
  written only when they change.

**Result.** 7.2 pJ per instruction on CoreMark, from 23.5, and 6.1 mW, from 19.9.
The gates alone took matmul from 16.0 to 7.2 pJ, the enables in the RTL from there
to 6.1. Cycle counts are the same as v3 on every program, and
the outputs of the gated netlist match the RTL in every cycle.

**Cost.** None in clock or IPC. There are 19,500 fewer cells, because an enable no longer needs
a multiplexer in front of every flop. The price only shows in the layout: a gated clock
arrives later than one that is not.

**What did not help.** I expected to gain from not comparing tags in queue
entries that are empty or already ready. Matmul stayed at 6.1 pJ
and branchy at 10.8. My guess is that the gates which
block the tags cost about what they save; I did not look further. It is not
in. Gating groups of two flops saved another 6% on matmul and branchy, but nearly all of
it in the predictor's counters, and it put a clock gate on every pair. That is a
bad trade once there is a clock tree, so I kept four.

**What went wrong on the way.** The replay of the netlist against the RTL
differed in 75 of 124,140 cycles. It was not the clock gates. After a mispredict
the map table gave the wrong register for `sp`, in the netlist only. yosys
ignored the lower bound of an array word when a slice was taken straight out of
it. No RTL test can see that. The table now reads the whole word first, and the
synthesis script stops on the warning yosys gave.

### v3: load latency

**What the reports said.** In v2 the oldest instruction was a load that had
not finished in 32% of cycles on Dhrystone and 23% on CoreMark, the largest
single loss. I first tried sizes: a bigger ROB, more registers and a bigger
issue queue change IPC by less than 1%, queues twice as big for loads and stores
or eight checkpoints by under 3%. It was latency, not capacity.

**What changed.** A load used to write its address into the load queue and be
picked from there a cycle later. Now it goes to the cache and the store queue
comparison straight from the address unit, if no load in the queue is ready to
go.

**Result.** Load to use is 4 cycles, from 5. A store read back and stored
again takes 5.1, from 7.6. CoreMark IPC is up 5%, Dhrystone 2%. The clock
did not move beyond noise, so that is also the gain in time. On Dhrystone it
is less than the noise of the clock and I would not claim it.

**Cost.** 1,450 more cells, one more way into the cache port.

**What went wrong on the way.** The first version put an adder in front of
the cache address and the store queue compare, and the clock went from 1.17 to
1.31 ns: more than the IPC was worth. Comparing base plus offset with a store's
address does not need the sum. Each bit can be checked with its neighbour, with
no carry chain. That brought the clock back, and I have a proof that the
short compare equals the long one.

### v2: timing

**What the reports said.** The slowest path was not where I expected it. It
went from the head of the ROB through "how many retire" into the 64-bit
`minstret` counter, 36 gates. Within 0.1 ns behind it were the redirect from
decode to fetch, rename, wakeup and select, and the store queue. One fix would
have uncovered the next, so I went through all of them.

**What changed.**

- The result of a branch goes into a register before it goes anywhere else. It
  used to reach the map table, the queues and fetch in the cycle of the compare.
- Decode redirects fetch a cycle later.
- An instruction gets its port when it enters the queue. In v1 the second ALU
  chose after the first had, two selects in a row inside the wakeup loop.
- Multiply and divide book the result bus a cycle ahead.
- The data of a forwarded store is read a cycle after the match.
- Retired instructions are counted a cycle late, the counter carries in two
  steps.

**Result.** The clock went from 1.54 to 1.17 ns. IPC went down by up to 5%
because a mispredict costs 10.7 cycles instead of 9.4 and a wrong jump target
costs one more. Instructions per second are up 25% on CoreMark.

**Cost.** 240 flops. 5% more energy per instruction on CoreMark, since the same
flops are clocked for more cycles.

**What went wrong on the way.** The wakeup and select loop cannot take a
register: an ALU result has to wake its consumer for the very next cycle, and a
bubble there costs every dependent pair. So everything around it had to get
shorter instead, which is why the port is chosen earlier. In v1 it was only the fifth
slowest block, behind the counters, the decode redirect, rename and the ROB.

### v1: correct and measured

All structures working, no attention to timing. 1.54 ns and 0.97 IPC on
CoreMark.

**What went wrong on the way.** The D-cache took a store in the same cycle in
which the load before it turned out to miss, and the refill took the port away
from under it. All directed tests passed. 107 of the first 200 random programs
did not.

## Microarchitecture

More in [docs/microarchitecture.md](docs/microarchitecture.md), including what
happens in each corner case.

### Rename

![rename](docs/img/rename.png)

64 physical registers. The map table keeps the speculative map, a copy per
checkpoint and the committed map. The free list is a circular queue, so undoing
a mispredict moves one pointer. When the second instruction of a pair uses what
the first one writes, it takes the new register from the first, not from the
map.

### Issue

![issue](docs/img/issue.png)

Oldest ready instruction first, up to three per cycle. An ALU instruction wakes
its consumers when it is selected, so dependent ones run back to back. A load
wakes them when it has hit, so nothing is ever cancelled.

### Loads and stores

![lsq](docs/img/lsq.png)

A load waits until every older store has its address, then takes its value from
the youngest older store to the same bytes or reads the cache. Stores write the
cache after they retire.

### Recovery

![recovery](docs/img/recovery.png)

All state is back one cycle after the mispredict is known. The rest of the
penalty is the front end filling up again. One mispredict, structure by
structure, with a waveform, is in [docs/recovery.md](docs/recovery.md).

## What limits it now

![stalls](docs/img/stalls.png)

Loads. On Dhrystone the oldest instruction is an unfinished load in 31% of cycles, on
CoreMark in 19%, on the pointer chase in 75%. The next step for speed would be to
wake the consumers of a load before it is known to hit and to replay them when it
does not. That is a cycle on every load, and the first thing in this core that
would have to be cancelled.

After layout, the clock is set by an ALU result going through the bypass into the
next add. A register there costs every pair of dependent instructions a cycle, so a
faster clock needs a faster adder and a smaller bypass, not another stage.

Power is still mostly flops. Queue entries hold wide instruction records, and the
predictor's 512 counter bits are clocked in every cycle.

## Verification

Every retired instruction is compared with Spike: pc, register value, memory
address and data, trap cause. It cannot be turned off. For each version that is
riscv-tests, my own trap tests and 1,000 random programs (over 4 million
instructions) on each of three configurations, one of them with an 8-entry ROB,
two free registers and a single checkpoint. 107 coverage bins have to be hit,
and 26 small bugs put into the RTL each have to be caught by a named test. The
free list and the rename stage are proved by induction on a small configuration.

Not done: riscv-formal, equivalence checking between RTL and netlist, and any
proof about the core as a whole. Details in
[docs/verification.md](docs/verification.md).

## Running it

    scripts/fetch_tests.sh      riscv-tests and CoreMark
    make lint test              everything on three configurations
    make mutate formal
    make bench V=v5             IPC and stall counters
    scripts/measure.sh v5       all of it, with synthesis and power
    scripts/report.py --plots   the tables and plots above
