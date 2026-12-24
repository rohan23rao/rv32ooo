# Layout

The core without its caches (`ooo_core`: front end, rename, issue queue, register
file, execution units, load/store queues, ROB, CSRs) placed and routed with
OpenROAD-flow-scripts on ASAP7. The caches need SRAM macros the library does not
have; their ports are pins at the edge.

These are open-source tools and a predictive 7 nm library. There is no foundry
signoff behind any of it, and it was not taped out.

![layout of v5](img/layout.png)

One color per block, black is the clock tree, the line is the slowest path. Gates
lose their block name in synthesis. `pnr/blocks.py` gives each the block that most of
its neighbours belong to, starting from the flops, which keep theirs.

## Setup

| | |
|---|---|
| library | ASAP7 7.5-track RVT, typical, 0.70 V, 25 C |
| core | 171 x 171 um square, 45% full before buffers and clock tree |
| layers | M2 to M7 for signals |
| clock uncertainty | 5% of the period plus 5 ps on setup, 10 ps on hold |
| timing | after detailed routing, extracted wires (OpenRCX), real clock tree |
| period asked for | 1,200 ps for v4 and v5 |

The router needs cells it can get at. The netlists here are synthesized with
`--routable`, which leaves out the smallest cells, so their clock and area are not the
ones in [results.md](results.md). In `rob` the difference was 3% in clock and 13% in
area.

    cd pnr
    python3 run.py --name v5_default --netlist NETLIST --period 1200 --io-latency 360
    python3 run.py --name v5_blocks  --netlist NETLIST --period 1200 --io-latency 360 --regions blocks
    python3 collect.py --name v5_default --period 1200 --out ../results/v5/layout_default.json

## Results

|  | v4, default | v5, blocks | v5, default |
|---|---|---|---|
| how far | global route | routed, extracted | routed, extracted |
| clock before layout, register to register, ns | 1.29 | 1.30 | 1.30 |
| clock after layout, register to register, ns | 1.28 | 1.34 | 1.25 |
| period asked for, ns | 1.20 | 1.20 | 1.20 |
| setup slack, register to register, ps | -75 | -135 | -43 |
| setup slack to the outputs, ps | 28 | 16 | 34 |
| TNS, ps | -3,497 | -49,684 | -1,960 |
| worst hold slack, ps | 11.9 | -11.5 | 2.0 |
| clock skew, ps | 181 | 205 | 172 |
| utilization, % | 49.5 | 49.8 | 49.6 |
| cell area, um2 | 14,439 | 14,514 | 14,466 |
| wire length, mm | 850 | 760 | 703 |
| routing demand, % of tracks | 25.7 | 27.7 | 25.8 |
| global routing overflow | 0 | 0 | 0 |
| router DRC errors left | not run | 0 | 0 |
| hold buffers | 0 | 19 | 87 |
| clock buffers | 3,539 | 3,511 | 3,540 |
| power, mW | not run | 10.3 | 10.0 |
| worst IR drop, mV | not run | 2.1 | 1.6 |

"Clock" is the period at which the slowest path between two registers just fits. Paths
to the pins are listed on their own, since they depend on what I assumed about the
caches.

Cells: 78,709 gates and flops, 3,540 clock buffers, 3,650 buffers for wires and timing.
Every layout asks for a period it does not reach, on purpose, so the tool keeps working on
the slowest paths. None of them is a finished block with positive slack.

The power here is the tool's own estimate with its default switching activity, not a
program, so it only compares layouts with each other. It does show the clock tree, which
the numbers in [results.md](results.md) leave out: the clock is 4.6 of 10.0 mW in v5.

IR drop is the flow's static analysis with ideal supplies at the top of the grid.
Timing is at the typical corner only. No antenna violations were reported.

## Two floorplans

In **default** the placer puts everything where it wants. In **blocks** the issue
queue, the register file and the execution units each have a region, side by side
in the middle, and the rest fills in around them. The idea was to keep the wakeup and
select loop and the path from the registers through the ALUs and back short, because
those cannot take another register.

![blocks floorplan](img/layout_blocks.png)

**The default won.** With the regions there is 8% more wire (760 against
703 mm), the routing demand goes from 25.8 to 27.7% of the tracks, power from 10.0 to
10.3 mW, and the clock from 1.25 to 1.34 ns. The total negative slack is 25 times
as large, and 11.5 ps of hold violation is left. The router also had a harder time:
both ended with no violations, but it took 31 more passes after the first instead
of 5.

I had the wrong idea of what is slow. The slowest path is the same loop in both, an
ALU result into the next operand. With the regions it covers 67 um, without them
122 um, so the floorplan did what I built it for. It is still slower, because wires
are only 12 to 17 ps of it. Its gates take 1,122 ps against 1,036. The regions fix how
dense those blocks are and keep clock buffers out, which end up in columns along the
edges (the black strips in the picture); skew goes from 172 to 205 ps. Meanwhile the
ROB and the load/store queues, pushed to the outside, need 32% and 15% more wire to
reach the middle.

At this size, 0.17 mm across, wires do not decide the floorplan. A hand-made one could
pay off with SRAM macros in the way or in a larger core. I did not try other shapes or
densities of the regions, so this says that this floorplan loses, not that every one
does.

## Synthesis against layout

The same v5 netlist, register to register, asked for 1.20 ns:

| | before layout | after layout |
|---|---|---|
| clock, ns | 1.30 | 1.25 |
| slowest path | fetch buffer pointer, predecode, into the decode register | ALU operand, adder, bypass, back to the ALU operand |
| slack of that ALU path, ps | 43 | -43 |

Two things happen at once. The layout tool resizes gates and adds buffers with the real
loads in view, which repairs the paths synthesis left slow: the front end path goes from
-97 to about -17 ps. And the clock is no longer ideal. The ALU loop loses 86 ps on
the way, and wires are only 17 ps of that path. The rest is gates driving real
wires, 3,650 added buffers and the skew.

So the ranking after synthesis is not the ranking after layout. In synthesis I would
have gone after predecode next. The layout says the bypass.

## The finding that went back into the RTL

The slowest path in the layout of v4 went from the quotient register of the
divider through the subtraction into the remainder register: 1,053 ps of gates
and 3 ps of wires, in a period of 1,200 ps with 65 ps of uncertainty. It should have
fit. It missed by 75 ps because of when the two clocks arrive:

| clock arrival after the clock tree, ps | v4 | v5 |
|---|---|---|
| quotient, divisor | 365, 364 | 382, 374 |
| remainder | 296 | 382 |
| difference in the loop | 69 | 0 |

The quotient hung behind a clock gate and the remainder did not. Both are
enabled in the same cycles, but the remainder was also cleared when a divide
starts. yosys makes a synchronous reset out of that, the reset becomes logic, and
the enable goes with it. A gate and the buffers behind it take about 40 to 70 ps, and the tree
does not make up for all of it.

In v5 the remainder is cleared by masking its input:

    if (start_i || run_q)
      rem_q <= (diff[32] ? shifted[31:0] : diff[31:0]) & {32{!start_i}};

| after the clock tree, same flow and target | v4 | v5 |
|---|---|---|
| worst slack, ps | -75 | -36 |
| total negative slack, ps | -4,526 | -1,671 |
| slowest path | inside the divider | ALU result through the bypass into the next add |

The period that follows from the slack improves by 3%, which alone would be within the
noise. The skew is not noise: it has a cause, and it is gone.

Across the core, gated flops see the clock about 35 ps later than the 1,300 that are
not gated. That is the price of v4 which the synthesis numbers did not show. What is
left are paths from late to early flops in the queues.

## What went wrong on the way

**Cells the router cannot reach.** The first layout of v1 went from 86,000
violations to 43,000 in one pass, and was still at 40,000 after the next. 80,618 of
its 102,698 cells were of a kind the platform excludes: small ones, with pins too
close together to route when they stand side by side. My synthesis scripts came
from a project that never went to layout and did not know about them. I also
lowered the utilization from 55% to 45%. A test with only the ROB routed clean
with the right cells.

**Hold buffers for nothing.** The same layout had 14,763 hold buffers, one
cell in eight. After the clock tree is built, a register launches a tree's
delay later, but the pins still assumed a clock without delay, and the hold
uncertainty stood in for a skew that was by then real. With the pins moved by the
same delay (`--io-latency`) and 10 ps of uncertainty, v5 needs 87.

**Data buffers on the gated clock.** My synthesis script splits nets with more
than 16 loads, because abc misses those a register drives. It also split the
clock behind every gate, which put uneven delay in front of the clock tree and
counted buffers as power. It leaves clocks alone now, and v4 was measured
again after that.

**Reading an old database.** ORFS keeps the files of an earlier run until
each stage has finished again. I once read the global route of an old netlist
against the cell names of a new one. The picture looked like noise. `collect.py`
now stops if a file is older than what it was made from.
