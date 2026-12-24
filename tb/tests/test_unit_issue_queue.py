"""issue_queue: a cycle-exact reference of select and wakeup, driven like a
small core: random dependences, late results, branches that kill."""
import random

import cocotb

from runner import run
from tbutil import (BR_RES, CKPTS, FU, IQ_UOP, WAKE, cat, pack, settle, split, start, tick, u,
                    unpack, width)

IDLE = dict(disp_valid_i=0, disp_uop_i=0, disp_rdy1_i=0, disp_rdy2_i=0, disp_mask_i=0,
            late_wake_i=0, late_slot_i=0, div_busy_i=0, load_wake_i=0, br_i=0, flush_i=0)
N = 16
W = width(IQ_UOP)


class Ent:
    def __init__(s, uid, fu, pd, wr, ps, mask, ckpt):
        s.uid, s.fu, s.pd, s.wr, s.ps, s.mask, s.ckpt = uid, fu, pd, wr, ps, mask, ckpt
        s.rdy = [False, False]
        s.p1 = False


def bind(slots, p1_less):
    """Port of each new entry: see the port binding comment in the RTL."""
    for s, e in enumerate(slots):
        if e is None:
            continue
        e.p1 = e.fu in ("BR", "CSR") or (e.fu == "ALU" and p1_less)
        if s == 1 and e.fu == "ALU" and slots[0] and slots[0].fu not in ("LD", "ST"):
            e.p1 = not slots[0].p1


def select(q, late, div_busy):
    """q is oldest first. Returns the entry each port takes."""
    ready = [e for e in q if all(e.rdy)]

    def first(cond):
        return next((e for e in ready if cond(e)), None)
    p0 = first(lambda e: (e.fu == "ALU" and not e.p1 and not late) or e.fu == "MUL"
               or (e.fu == "DIV" and not div_busy))
    p1 = first(lambda e: e.p1)
    p2 = first(lambda e: e.fu in ("LD", "ST"))
    return [p0, p1, p2]


@cocotb.test()
async def random_program(dut):
    await start(dut, **IDLE)
    rng = random.Random(6)
    q, uid = [], 0
    busy = set()                        # registers whose value is not on its way
    used = set()                        # destinations that may not be reused yet
    loads, lates = [], []               # issued, waiting to broadcast
    active, resolving = [], []          # checkpoints in program order; branches issued
    full = empty = kills = triple = 0
    room, p1_less = N, False            # both come from registers
    for cyc in range(30000):
        phase = (cyc // 300) % 3
        # ---- events of this cycle ----
        flush = rng.random() < 0.002
        br = resolving.pop(rng.randrange(len(resolving))) if resolving and rng.random() < 0.3 \
            else None
        wrong = br is not None and rng.random() < 0.3
        lw = loads.pop(0) if loads and rng.random() < 0.4 else None
        late = lates.pop(0) if lates and rng.random() < 0.4 else None
        div_busy = any(e.fu == "DIV" for e in lates) or (late is not None and late.fu == "DIV")
        dut.load_wake_i.value = pack(WAKE, valid=int(lw is not None and lw.wr),
                                     pd=lw.pd if lw else 0)
        dut.late_slot_i.value = int(late is not None)
        dut.late_wake_i.value = pack(WAKE, valid=int(late is not None and late.wr),
                                     pd=late.pd if late else 0)
        dut.div_busy_i.value = int(div_busy)
        dut.br_i.value = pack(BR_RES, valid=int(br is not None), mispredict=int(wrong),
                              ckpt=br.ckpt if br else 0)
        dut.flush_i.value = int(flush)

        # ---- expected issue ----
        gnt = select(q, late is not None, div_busy)
        kill = {active[i] for i in range(active.index(br.ckpt), len(active))} if wrong else set()

        def dead(e):
            return flush or bool(kill & e.mask)
        wakes = {e.pd for e in gnt[:2] if e and e.wr and e.fu in ("ALU", "BR", "CSR")}
        wakes |= {e.pd for e in (lw, late) if e is not None and e.wr}

        # ---- dispatch ----
        new = []
        if not wrong and not flush:
            want = rng.choice((0, 1, 2, 2)) if phase else rng.choice((0, 0, 0, 1))
            took_ckpt = False
            for _ in range(min(want, room)):
                fu = rng.choice(("ALU", "ALU", "ALU", "BR", "MUL", "DIV", "LD", "ST"))
                ids = [c for c in range(CKPTS) if c not in active]
                if fu == "BR" and (not ids or took_ckpt):
                    fu = "ALU"
                free = [p for p in range(1, 64) if p not in used]
                wr = fu != "ST" and rng.random() < 0.8 and bool(free)
                pd = rng.choice(free) if wr else 0
                near = [e.pd for e in q[-4:] + new if e.wr] or [0]
                ps = [rng.choice(near) if rng.random() < 0.6 else 0 for _ in range(2)]
                e = Ent(uid, fu, pd, wr, ps, set(active) - ({br.ckpt} if br else set()), 0)
                uid += 1
                e.rdy = [p not in busy or p in wakes for p in ps]
                e.rdy = [r and all(p != o.pd or not o.wr for o in new)
                         for r, p in zip(e.rdy, ps)]
                if fu == "BR":
                    e.ckpt = ids[0]
                    took_ckpt = True
                    active.append(ids[0])
                if wr:
                    used.add(pd)
                new.append(e)
        slots = new if len(new) == 2 or not new or rng.random() < 0.5 else [None] + new
        bind(slots, p1_less)
        dut.disp_valid_i.value = cat([int(e is not None) for e in slots], 1)
        fields = [pack(IQ_UOP, fu=FU[e.fu], imm=e.uid, wr=int(e.wr), pd=e.pd, ps1=e.ps[0],
                       ps2=e.ps[1], ckpt=e.ckpt) if e else 0 for e in slots]
        dut.disp_uop_i.value = cat(fields, W)
        dut.disp_rdy1_i.value = cat([int(e.rdy[0]) if e else 0 for e in slots], 1)
        dut.disp_rdy2_i.value = cat([int(e.rdy[1]) if e else 0 for e in slots], 1)
        dut.disp_mask_i.value = cat([sum(1 << c for c in e.mask) if e else 0 for e in slots], CKPTS)
        await settle()

        # ---- compare ----
        assert u(dut.free_o) == room, f"cycle {cyc}: free"
        room = N - len(q) - len(new)
        p1_less = sum(e.p1 for e in q) < sum(not e.p1 and e.fu not in ("LD", "ST") for e in q)
        v = split(u(dut.iss_valid_o), 1, 3)
        up = [unpack(IQ_UOP, x) for x in split(u(dut.iss_uop_o), W, 3)]
        for p, e in enumerate(gnt):
            want = e is not None and not dead(e)
            assert v[p] == int(want), f"cycle {cyc} port {p}: valid {v[p]}, want {want}"
            if want:
                assert up[p]["imm"] == e.uid, f"cycle {cyc} port {p}: #{up[p]['imm']}, want #{e.uid}"
        full += len(q) == N
        empty += len(q) == 0
        kills += bool(kill)
        triple += all(gnt)

        # ---- advance ----
        for e in gnt:
            if e is None:
                continue
            q.remove(e)
            if dead(e):
                used.discard(e.pd)
                continue
            if e.fu in ("LD",):
                loads.append(e)
            elif e.fu in ("MUL", "DIV"):
                lates.append(e)
            elif e.fu == "BR":
                resolving.append(e)
        for e in q:
            e.rdy = [r or p in wakes for r, p in zip(e.rdy, e.ps)]
        busy -= wakes
        for e in q:
            if dead(e) and e.wr:
                busy.discard(e.pd)
                used.discard(e.pd)
        q = [e for e in q if not dead(e)] + new
        for lst in (loads, lates, resolving):
            for e in list(lst):
                if dead(e):
                    lst.remove(e)
                    busy.discard(e.pd)
                    used.discard(e.pd)
        busy |= {e.pd for e in new if e.wr}
        if br is not None:
            for e in q + loads + lates + resolving:
                e.mask = e.mask - {br.ckpt}
            if wrong:
                del active[active.index(br.ckpt):]
            else:
                active.remove(br.ckpt)
        if flush:
            active.clear()
        # a register can be reused once it is ready and nothing reads it
        reading = {p for e in q for p in e.ps} | {e.pd for e in q + loads + lates if e.wr}
        used = {p for p in used if p in busy or p in reading}
        await tick(dut)
    assert full > 100 and empty > 100 and kills > 100 and triple > 100, (full, empty, kills, triple)


def test_issue_queue():
    run("issue_queue", "test_unit_issue_queue", ["issue/issue_queue.sv"])
