# Verification

Verilator simulates the RTL with its assertions compiled in. Spike, the RISC-V
reference model, runs beside it.

## Comparison with Spike

Every instruction the core retires is executed on Spike in the same simulator
call. The pc, the instruction, the destination register and its value, the
memory address and store data, and the cause and value of a trap have to match.
The first difference stops the run and prints the last 20 commits. It is on in
every run, and there is no option to turn it off.

The register value is read out of the physical register file at the place the
committed map says, not from a result bus. A wrong mapping is found when the
instruction retires, not when somebody reads it.

`mcycle` and the event counters depend on timing, which Spike does not have.
For a read of one of those, Spike gets the core's value.

## Tests

| what | how many |
|---|---|
| unit tests against small Python models | free list, map table, issue queue, load/store unit, predictor and return stack, divider |
| riscv-tests | rv32ui and rv32um |
| own trap programs | misaligned, illegal, `ecall`, `ebreak`, CSRs, stores around a trap |
| random programs | 1,000 per configuration and version |

The 54 directed programs run on three configurations, each with fixed and with
random memory latency: 324 runs. The random programs (`scripts/randprog.py`) are weighted towards what
hurts: pairs with dependences, both slots writing one register, branches that
depend on loads and divides, loads and stores of different sizes on a few
addresses, traps next to branches. Memory latency and stalls are random too.

Configurations:

| | ROB | registers | checkpoints | issue queue | LQ, SQ | |
|---|---|---|---|---|---|---|
| default | 32 | 64 | 4 | 16 | 8, 8 | |
| in order | 32 | 64 | 4 | 16 | 8, 8 | `IN_ORDER_ISSUE` |
| tiny | 8 | 34 | 1 | 2 | 2, 2 | everything is full or empty most of the time |

`make test` runs all of it. `make quick` is what I ran before each RTL commit.

## Coverage

107 bins in `tb/harness/coverage.sv`: each corner case in
[microarchitecture.md](microarchitecture.md), every queue full and empty, each
overlap of store and load sizes, and a mispredict and a trap in each state of
the back end. The random run fails on a bin that stayed empty, unless
`run_random.py` lists it as unreachable for that configuration with the reason.
It also fails when a listed bin is hit.

| configuration | hit | listed as unreachable |
|---|---|---|
| default | 107 | |
| in order | 106 | a load waiting for a store's address: in order, the store has computed it first |
| tiny | 104 | three issued in one cycle (two entries); a nested checkpoint, and one freed and taken in the same cycle (there is one) |

## Mutations

26 small bugs, put into the RTL one at a time. Each has to be caught by the
test named for it.

| name | the bug | caught by |
|---|---|---|
| free-the-new-register | commit frees the register it just wrote instead of the old one | 40 random programs |
| no-pair-check | slot 1 reads the map without looking at slot 0's destination | unit test, map table |
| pair-same-destination | both slots write the same register; slot 1 frees the wrong one | unit test, map table |
| free-list-not-restored | registers taken on the wrong path are never given back | unit test, free list |
| checkpoint-one-slot-late | a branch in slot 0 checkpoints the map after slot 1 | unit test, map table |
| slot1-misses-branch | slot 1 does not carry the mask bit of the branch in slot 0 | 40 random programs |
| nested-checkpoint-leaks | a mispredict does not free the checkpoints of younger branches | 100 random programs |
| issue-on-one-operand | the second source is not waited for | unit test, issue queue |
| killed-entry-stays | a mispredict leaves killed instructions in the queue | unit test, issue queue |
| youngest-first | a new entry is marked older than the ones already there | unit test, issue queue |
| killed-divide-wakes | a killed divide finishes, writes its register and wakes a consumer | 100 random programs |
| killed-multiply-writes | a multiply killed in its second stage still writes back | 200 random programs |
| no-bypass-from-port-1 | back-to-back results of ALU 1 are read from the register file | riscv-tests |
| divide-by-zero-sign | the all-ones quotient of a divide by zero is negated | unit test, div |
| forward-from-oldest | of two matching stores the older one is forwarded | unit test, lsu |
| load-passes-unknown-store | a load goes although an older store has no address yet | unit test, lsu |
| direct-load-passes-store | a load goes straight from the address unit past a store with no address | unit test, lsu |
| direct-compare-drops-carry | the address compare without a carry chain forgets the carry | unit test, lsu |
| partial-overlap-forwards | a store that covers only part of a load is forwarded | unit test, lsu |
| flush-drops-committed-store | an exception also clears stores that had committed | trap programs |
| store-overtakes-missing-load | the bug the random programs found: a store enters behind a load that misses | 100 random programs |
| commit-past-exception | the second instruction of a pair retires although it trapped | trap programs |
| youngest-exception-wins | a younger exception found later replaces the held older one | 100 random programs |
| mispredict-beats-exception | in the same cycle, a younger mispredict redirects fetch instead of the trap | 200 random programs |
| wrong-path-decode-kept | a mispredict leaves the decoded wrong-path pair waiting for rename | riscv-tests |
| return-stack-not-repaired | a mispredict restores the pointer but not the top entry | unit test, ras |

## Formal

`make formal`, with SymbiYosys. All of it is on small configurations.

| | what is proved | how |
|---|---|---|
| free list | a register is given out once until it is freed; the count is right; restoring gives back exactly what was taken | induction, any number of cycles |
| rename | free list, map table and checkpoints together, with 36 registers, 4 instructions in flight, 2 checkpoints and any order of rename, resolve, commit and flush: every physical register is in exactly one place, x0 is never mapped, a checkpoint holds what the map was, no mask names a branch that is gone | induction, any number of cycles |
| `sum_eq` | the address compare without a carry chain equals an adder and a compare | all inputs |

The mutations in `rtl/rename` are also given to the formal run (`--mutants`),
and the same properties have to fail.

Not proved: the default sizes, the busy table, the issue queue, the load/store unit, and
anything about the core as a whole. The proofs
were last run in full on v4. v5 changes only the divider, which none of them reads.
riscv-formal was not run and the core has no RVFI port. The testbench collects the same
information at retirement for the comparison with Spike.

## Gate level

For the power numbers, the mapped netlist of the whole core with its caches is
simulated with the pins recorded from the RTL, and every output is compared in
every cycle. This is a simulation with no delays, over the benchmark programs
only. It is not an equivalence proof.

It found something the RTL tests cannot see. In v4 one run differed in 75 of
124,140 cycles. The register that the map gave for `sp` after a mispredict was
not the one in the RTL. yosys ignored the lower bound of an array element
(`[191:6]`) when a slice was taken directly out of the array, and printed only
a warning. The map table now reads the whole word first, and the synthesis
script treats that warning as an error.

## Bugs found by the random programs

The one that took longest was in the D-cache. A store was accepted in the same
cycle in which the load ahead of it turned out to miss, and was left waiting in
a cache whose port the refill had taken. All directed tests passed; 107 of the first 200
random programs did not. It is kept as a mutation.

## What is not done

- No riscv-formal, no equivalence check between RTL and netlist.
- No reset or clock-domain checks beyond lint: there is one of each.
- No test of `fence.i` or self-modifying code; `fence.i` is illegal here.
- Spike and the core see the same memory model. A bug shared by my testbench
  memory and nothing else would be found, one in my reading of the
  specification for the CSRs might not be.
