# Recovery from a mispredict

One wrong branch, from the comparison to the first correct instruction.

![recovery](img/recovery.png)

The same thing in a simulation of the `branchy` program, drawn by
`scripts/waveform.py`:

![waveform](img/recovery_wave.png)

**Cycle 0. The branch is compared.** It is in X on port 1. Its predicted
direction or target is wrong. The result goes into a register. Everything else
carries on: two wrong-path instructions are renamed in this cycle and two are
selected.

**Cycle 1. The result is broadcast.** `br` carries the checkpoint number of the
branch and the correct target. Everything below happens in this one cycle:

- *Issue queue, issue register, operand register, multiplier, divider, loads
  in flight*: every instruction whose mask has the branch's bit loses its valid
  bit. Selection is masked too, so nothing killed leaves the queue. In the
  waveform the queue goes from 3 entries to none.
- *Map table*: the checkpoint is copied over the speculative map.
- *Free list*: the head goes back to where it was after the branch was renamed.
  The registers the wrong path took are free again without being pushed. In the
  waveform, 9 back to 2.
- *Busy table*: nothing. A killed instruction leaves its register marked busy,
  but the register is free, and the mark is right again once it is allocated.
- *Reorder buffer*: the tail goes back to the entry after the branch. 6 back to
  1e.
- *Load and store queue*: the tails go back to their checkpoints. Stores that
  have committed are older than any branch in flight and stay.
- *Checkpoints*: the branch gives up its own and those of younger branches.
- *Predictor*: history, return stack pointer and top entry come from the
  checkpoint. The counter and the BTB learn the outcome.
- *Fetch*: pc takes the target. The fetch buffer and the decode register are
  emptied.

**Cycle 2.** All state is what it was right after the branch was renamed. The
pc in the waveform is `0458`, the correct target, and the cache is reading it.

**Cycle 3.** The cache hits, two instructions go into the fetch buffer.

**Cycle 4.** Decode. **Cycle 5.** Rename: the ROB tail moves again in the
next cycle. **Cycle 6.** The first correct instruction is selected. It is in X
in cycle 8.

## Why there is no walk

The alternative to checkpoints is to walk the reorder buffer backwards and undo
the map one pair at a time. It needs no copies, but takes up to 16 cycles with
32 entries. Checkpoints cost 4 x 186 flops for the map alone, and with four of
them a branch sometimes waits at rename. What the number of checkpoints does to
IPC is measured in [results.md](results.md).

## Where the cycles go

State is back after one cycle. The rest of the penalty is refilling the front
end. Cycle 1 exists since v2: before that the comparison went straight into all
of the structures above, and that was a slow path in each of them.

## Exceptions

An exception waits until its instruction is the oldest. Then no checkpoint is
needed: the committed map is copied, the free list head goes to the committed
head, and all queues are emptied except for stores that have committed. If a
branch is found wrong in the same cycle it is younger, and the exception wins.
