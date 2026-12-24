"""free_list: against the rename model with random allocation, commit,
mispredicts and flushes, and the two ends of its range."""
import random

import cocotb

from models.rename_model import RenameModel
from runner import run
from tbutil import PREG_W, cat, settle, split, start, tick, u

IDLE = dict(alloc_i=0, first_i=0, free_i=0, free_preg_i=0, ckpt_we_i=0, ckpt_id_i=0, ckpt_slot_i=0,
            restore_i=0, restore_id_i=0, flush_i=0)


async def drive(dut, m, rng, p_alloc, p_commit, live):
    """One random cycle. live: checkpoints that may be restored, oldest first."""
    for k in IDLE:
        getattr(dut, k).value = 0
    # what leaves: commits first, they are visible to nothing else this cycle
    n_free = len(m.free)
    oldest_ckpt = m.ckpt[live[0]][1] - m.base if live else 1 << 30
    commits = min(sum(rng.random() < p_commit for _ in range(2)), len(m.inflight), oldest_ckpt)
    ev = rng.random()
    flush = ev < 0.01
    restore = not flush and ev < 0.06 and bool(live)
    alloc = [0, 0]
    if not (flush or restore):
        alloc = [int(rng.random() < p_alloc) for _ in range(2)]
        while sum(alloc) > n_free:
            alloc[alloc.index(1)] = 0
    dut.alloc_i.value = cat(alloc, 1)
    dut.first_i.value = alloc[0]
    olds = [m.inflight[i][2] for i in range(commits)]
    dut.free_i.value = (1 << commits) - 1
    dut.free_preg_i.value = cat(olds, PREG_W)
    take = None
    free_ids = [c for c in range(4) if c not in live]
    if not (flush or restore) and free_ids and rng.random() < 0.2:
        take = (free_ids[0], rng.randrange(2))
        dut.ckpt_we_i.value, dut.ckpt_id_i.value, dut.ckpt_slot_i.value = 1, take[0], take[1]
    dut.flush_i.value = int(flush)
    if restore:
        r = rng.randrange(len(live))
        dut.restore_i.value, dut.restore_id_i.value = 1, live[r]
    await settle()

    assert u(dut.free_cnt_o) == len(m.free), "free count"
    got = split(u(dut.preg_o), PREG_W, 2)
    k = 0
    for s in range(2):
        if alloc[s]:
            assert got[s] == m.free[k], f"slot {s} got p{got[s]}, wanted p{m.free[k]}"
            k += 1
    # the model, in program order: allocations are younger than the commits
    for s in range(2):
        if alloc[s]:
            m.rename(rng.randrange(1, 32))
        if take and take[1] == s:
            m.save(take[0])
            live.append(take[0])
    for _ in range(commits):
        m.commit()
    if flush:
        m.flush()
        live.clear()
    elif restore:
        m.restore(live[r])
        del live[r:]
    elif live and rng.random() < 0.15:
        live.pop(0)                     # resolved correctly
    await tick(dut)


@cocotb.test()
async def random_traffic(dut):
    await start(dut, **IDLE)
    rng, m, live = random.Random(1), RenameModel(), []
    for i in range(20000):
        phase = (i // 500) % 4          # drain, fill, and in between
        await drive(dut, m, rng, (0.9, 0.5, 0.95, 0.2)[phase], (0.2, 0.5, 0.0, 0.9)[phase], live)


@cocotb.test()
async def empties_and_refills(dut):
    """All 32 leave, then freeing and allocating go on in the same cycles."""
    await start(dut, **IDLE)
    rng, m = random.Random(2), RenameModel()
    for _ in range(40):
        await drive(dut, m, rng, 1.0, 0.0, [])
        if not m.free:
            break
    # one more cycle without events to see the empty list
    for k in IDLE:
        getattr(dut, k).value = 0
    await settle()
    assert u(dut.free_cnt_o) == len(m.free)
    for _ in range(200):
        await drive(dut, m, rng, 1.0, 1.0, [])


def test_free_list():
    run("free_list", "test_unit_free_list", ["rename/free_list.sv"])
