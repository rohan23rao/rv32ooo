"""map_table: against the rename model. Pairs are drawn from few registers so
that most of them depend on each other."""
import random

import cocotb

from models.rename_model import RenameModel
from runner import run
from tbutil import PREG_W, cat, settle, split, start, tick, u

IDLE = dict(rs1_i=0, rs2_i=0, rd_i=0, we_i=0, pd_i=0, commit_we_i=0, commit_rd_i=0,
            commit_pd_i=0, ckpt_we_i=0, ckpt_id_i=0, ckpt_slot_i=0, restore_i=0,
            restore_id_i=0, flush_i=0)


@cocotb.test()
async def random_pairs(dut):
    await start(dut, **IDLE)
    rng, m, live = random.Random(3), RenameModel(), []
    seen = set()
    for _ in range(20000):
        regs = rng.choice((4, 32))
        rs1, rs2 = ([rng.randrange(regs) for _ in range(2)] for _ in range(2))
        rd = [rng.randrange(1, regs) for _ in range(2)]
        we = [int(rng.random() < 0.7) for _ in range(2)]
        ev = rng.random()
        flush, restore = ev < 0.02, 0.02 <= ev < 0.08 and bool(live)
        if flush or restore:
            we = [0, 0]
        while sum(we) > len(m.free):
            we[we.index(1)] = 0
        oldest = m.ckpt[live[0]][1] - m.base if live else 1 << 30
        commits = min(rng.randrange(3), len(m.inflight), oldest)
        com = m.inflight[:commits]
        ids = [c for c in range(4) if c not in live]
        take = (ids[0], rng.randrange(2)) if ids and not (flush or restore) \
            and rng.random() < 0.2 else None
        pick = rng.randrange(len(live)) if restore else 0

        # the model renames in order and says what every lookup must give
        want = []
        pds = [0, 0]
        for s in range(2):
            old = m.spec[rd[s]]
            want.append((m.spec[rs1[s]], m.spec[rs2[s]], old))
            if we[s]:
                pds[s], _ = m.rename(rd[s])
            if take and take[1] == s:
                m.save(take[0])
        if we[0] and rs1[1] == rd[0]:
            seen.add("raw")
        if we[0] and we[1] and rd[0] == rd[1]:
            seen.add("waw")

        dut.rs1_i.value, dut.rs2_i.value, dut.rd_i.value = cat(rs1, 5), cat(rs2, 5), cat(rd, 5)
        dut.we_i.value, dut.pd_i.value = cat(we, 1), cat(pds, PREG_W)
        dut.first_i.value = we[0]
        dut.commit_we_i.value = (1 << commits) - 1
        dut.commit_rd_i.value = cat([c[0] for c in com], 5)
        dut.commit_pd_i.value = cat([c[1] for c in com], PREG_W)
        dut.ckpt_we_i.value = int(take is not None)
        dut.ckpt_id_i.value, dut.ckpt_slot_i.value = take or (0, 0)
        dut.restore_i.value, dut.flush_i.value = int(restore), int(flush)
        dut.restore_id_i.value = live[pick] if restore else 0
        await settle()
        p1, p2, po = (split(u(x), PREG_W, 2) for x in (dut.ps1_o, dut.ps2_o, dut.pd_old_o))
        for s in range(2):
            assert (p1[s], p2[s], po[s]) == want[s], \
                f"slot {s} rs {rs1[s]},{rs2[s]} rd {rd[s]}: got {(p1[s], p2[s], po[s])}, want {want[s]}"

        for _ in range(commits):
            m.commit()
        if take:
            live.append(take[0])
        if flush:
            m.flush()
            live.clear()
        elif restore:
            m.restore(live[pick])
            del live[pick:]
        elif live and rng.random() < 0.15:
            live.pop(0)
        await tick(dut)
    assert seen == {"raw", "waw"}


def test_map_table():
    run("map_table", "test_unit_map_table", ["rename/map_table.sv"])
