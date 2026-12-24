# Microarchitecture

![architecture](img/arch.png)

RV32IM, machine mode, precise exceptions. Two instructions are fetched,
renamed, dispatched and retired per cycle; up to three are issued. All sizes
are in `rtl/pkg/ooo_pkg.sv` and can be overridden with a define.

| | size |
|---|---|
| physical registers | 64, 6 read and 3 write ports, flops |
| reorder buffer | 32 |
| issue queue | 16, unified |
| load queue, store queue | 8, 8 |
| branch checkpoints | 4 |
| BTB | 64 entries, two banks |
| gshare | 256 two-bit counters, two banks, 7 bits of history |
| return stack | 8 |
| caches | 4 KB each, direct mapped, 32-byte lines, blocking |

## The pipeline

| stage | what happens |
|---|---|
| F0 | pc to the I-cache and the predictor, next pc back in the same cycle |
| F1 | hit or miss, up to two instructions into the fetch buffer |
| D | decode, return stack, check of jump targets |
| R | rename and dispatch |
| IS | wakeup and select |
| RR | register read and bypass |
| X | execute, or the address of a load or store |
| M1, M2 | loads: hit or forward, then register write |

An ALU result goes from X into the next instruction's operand register. A
load costs 4 cycles to its first use, a multiply 3, a divide about 40.

## Front end

Fetch takes an aligned 8-byte group per cycle. The BTB says which slot holds a
branch and where it goes, gshare says whether a conditional one is taken.
Fetch only starts a group when the buffer has room for it and for the one in
F1, so F1 never has to hold.

Decode corrects what it can without executing: a `jal` or taken branch with a
wrong or missing BTB target, a return whose target is on the return stack, and
a prediction on something that is not a branch. The correction is registered
and redirects fetch in the next cycle.

The history register is updated with the prediction. Every branch carries the
history from before it, and the return stack pointer and top entry from after
it, into its checkpoint.

## Rename

![rename](img/rename.png)

The map table has three things: the speculative map, one full copy per
checkpoint, and the committed map. The free list is a circular queue with
exactly NPHYS - 32 places. Taking a register moves the head. Committing puts
the old mapping back at the tail. Registers between the committed head and the
head belong to instructions in flight and are not overwritten, so undoing a
mispredict is moving the head back.

The slots go in order. If only slot 0 has everything it needs, it goes alone.
Without that, one checkpoint or a two-entry queue would deadlock on a pair
that needs two.

Conditional branches and `jalr` take a checkpoint. `jal` does not: its target
is known at decode. Each instruction carries a mask with one bit for every
older branch that has not resolved. A correct branch clears its bit
everywhere, a wrong one kills whatever has it set.

CSR instructions and `mret` wait for the reorder buffer to drain and run
alone.

## Issue

![issue](img/issue.png)

One queue, three ports: ALU, multiply and divide on port 0; ALU, branch and
CSR on port 1; addresses on port 2. ALU instructions are bound to a port at
dispatch. Entries do not move. Age is a matrix: bit (i, j) says entry j is
older than entry i, and a request wins when no older one is requesting.

An ALU instruction broadcasts its tag when it is selected. Multiply and divide
book the result bus of port 0 a cycle ahead and broadcast then. A load
broadcasts only when it has hit or been forwarded, so a wakeup is never taken
back and there is no replay.

`IN_ORDER_ISSUE` keeps an instruction in the queue while an older one stays.
Everything else is the same, which makes it a fair baseline for what
out-of-order issue buys.

## Loads and stores

![lsq](img/lsq.png)

A load waits until every older store has its address. It then compares its
bytes with all older stores and takes the youngest match, or reads the cache.
This gives up some loads that could have gone early. In exchange no load is
ever wrong, so there is no violation check and no replay path.

A store writes address and data into the queue when it executes, and the cache
after it retires, in order. It leaves the queue when the cache has written it.

## Commit

The reorder buffer retires up to two per cycle from the head. It holds no
results. Exceptions wait for the head: one register keeps the oldest one seen
so far. When it gets there, everything is flushed, the committed map is copied
into the speculative one, and fetch goes to `mtvec`.

## Corner cases

| case | what happens |
|---|---|
| slot 1 reads what slot 0 writes | slot 1 gets slot 0's new register, not the map's, and is marked not ready |
| both slots write the same register | the map takes slot 1's; slot 1's old register is slot 0's new one |
| branch in slot 0 | the checkpoint is the map after slot 0 only |
| branch in slot 1 | the checkpoint is the map after both |
| two branches in a pair | slot 0 goes, slot 1 waits a cycle: one checkpoint per cycle |
| no checkpoint free | the branch waits at rename. One freed by a branch resolving this cycle can be used in the same cycle |
| free list fills and empties in one cycle | the count comes from registers, so a register freed now can be taken in the next cycle, never in this one |
| divide killed halfway | the divider stops and the port is free for the next divide. It has not booked the bus, and a booking made earlier is dropped |
| store overlaps part of a load | the load waits until that store is in the cache. Taking bytes from both would need a merge on the slowest path of this block, for a case that is rare in compiled code |
| exception and mispredict in the same cycle | the exception wins. It is at the head of the reorder buffer, so the branch is younger and about to be killed |
| mispredict during an I-cache miss | a miss seen in the cycle of the redirect is dropped. A refill already running completes, since the line is right and only maybe not needed; the correct path waits for it |
| store and load for one cache port | the load goes first, unless the store queue is full |
| load behind a load that misses | it waits for the refill, even when a store could forward to it; the cache is blocking and a load takes the port before it knows |
| misaligned jump target | exception on the jump, not on its target, as the specification says |

## Design rules

Each of these is an assertion that is on in every simulation, in the RTL or in
`tb/harness/monitor.sv`:

- Every physical register is in exactly one place, checked every cycle.
- x0 is never allocated, never written and reads as zero.
- An instruction issues once, and only with its operands ready.
- After a flush, nothing killed writes a register, wakes a consumer, sends a
  store or raises an exception.
- A load never returns a value older than the youngest older store to the
  same bytes. This one is checked by the comparison with Spike.

## CSRs

`mtvec` (direct mode), `mepc`, `mcause`, `mtval`, `mstatus` (MIE, MPIE, MPP),
`mcycle`, `minstret`, `mhpmcounter3` (mispredicts), `mhpmcounter4` (D-cache
misses), `mhpmcounter5` (I-cache misses). Anything else is an illegal
instruction. `fence` does nothing, since there is one core and one memory
port.
