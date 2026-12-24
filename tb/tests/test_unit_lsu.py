"""lsu: the forwarding cases one by one, then random programs against a plain
sequential memory. The D-cache is a Python model with random misses."""
import random

import cocotb

from runner import run
from tbutil import (BR_RES, CKPTS, COMMIT, EXC, FU, IQ_UOP, WB, cat, pack, settle, start,
                    tick, u, unpack, width)

IDLE = dict(disp_ld_i=0, disp_st_i=0, disp_uop_i=0, disp_mask_i=0, ckpt_we_i=0, ckpt_id_i=0,
            ckpt_slot_i=0, agu_valid_i=0, agu_uop_i=0, agu_mask_i=0, agu_addr_i=0, agu_base_i=0,
            agu_data_i=0,
            commit_i=0, br_i=0, flush_i=0, dc_ld_ready_i=0, dc_st_ready_i=0, dc_resp_hit_i=0,
            dc_resp_data_i=0, dc_store_done_i=0)
LB, LH, LW, LBU, LHU = 0, 1, 2, 4, 5
SB, SH, SW = 0, 1, 2


def nbytes(f3):
    return 1 << (f3 & 3)


class Op:
    def __init__(s, store, f3, addr, data=0):
        s.store, s.f3, s.addr, s.data = store, f3, addr, data
        s.agu = s.done = False
        s.mask, s.value = set(), None


class Bench:
    """One operation dispatched at a time or two; the test decides which
    addresses are computed when."""

    def __init__(s, dut, rng=None, p_miss=0.0):
        s.dut, s.rng, s.p_miss = dut, rng or random.Random(0), p_miss
        s.mem = {}                      # what the cache holds, by byte
        s.ops, s.seq = [], 0            # in flight, oldest first
        s.arch = {}                     # memory in program order, committed
        s.lq = s.sq = 0
        s.s1 = None
        s.busy = 0
        s.refill = None
        s.saved = {}

    def rd(s, m, a, n):
        return sum(m.get(a + i, (a + i) & 0xFF) << (8 * i) for i in range(n))

    def want(s, op):
        """Value of a load: committed memory, then the older stores in order."""
        m = dict(s.arch)
        for o in s.ops:
            if o is op:
                break
            if o.store:
                for i in range(nbytes(o.f3)):
                    m[o.addr + i] = (o.data >> (8 * i)) & 0xFF
        v = s.rd(m, op.addr, nbytes(op.f3))
        bits = 8 * nbytes(op.f3)
        if op.f3 < 3 and v >> (bits - 1):
            v |= (0xFFFFFFFF << bits) & 0xFFFFFFFF
        return v

    def uop(s, op, imm=0):
        return pack(IQ_UOP, fu=FU["ST" if op.store else "LD"], funct3=op.f3, wr=int(not op.store),
                    pd=op.tag + 1 if not op.store else 0, rob=op.tag, lq=op.lq, sq=op.sq,
                    imm=imm)

    async def cycle(s, disp=(), agu=None, commit=0, br=None, save=None, flush=False):
        d = s.dut
        for k in IDLE:
            getattr(d, k).value = 0
        for op in disp:
            op.tag = s.seq % 32
            s.seq += 1
            op.lq, op.sq = s.lq, s.sq
            if op.store:
                s.sq = (s.sq + 1) % 8
            else:
                s.lq = (s.lq + 1) % 8
            s.ops.append(op)
        W = width(IQ_UOP)
        if disp:
            d.disp_ld_i.value = cat([int(not o.store) for o in disp], 1)
            d.disp_st_i.value = cat([int(o.store) for o in disp], 1)
            d.disp_uop_i.value = cat([s.uop(o) for o in disp], W)
            d.disp_mask_i.value = cat([sum(1 << c for c in o.mask) for o in disp], CKPTS)
        if save is not None:
            d.ckpt_we_i.value, d.ckpt_id_i.value, d.ckpt_slot_i.value = 1, save, 1
            s.saved[save] = (len(s.ops), s.lq, s.sq)
        if agu:
            agu.agu = True
            base = random.Random(agu.tag * 7919 + agu.addr).getrandbits(32)
            d.agu_valid_i.value, d.agu_base_i.value = 1, base
            d.agu_uop_i.value = s.uop(agu, (agu.addr - base) & 0xffffffff)
            d.agu_addr_i.value, d.agu_data_i.value = agu.addr, agu.data
        if commit:
            d.commit_i.value = cat([pack(COMMIT, valid=1, is_ld=int(not o.store), is_st=int(o.store))
                                    for o in s.ops[:commit]], width(COMMIT))
        if br:
            d.br_i.value = pack(BR_RES, valid=1, mispredict=int(br[1]), ckpt=br[0])
        d.flush_i.value = int(flush)

        # ---- cache ----
        s1, idle = s.s1, s.busy == 0
        d.dc_ld_ready_i.value = int(idle and not (s1 and s1[0] == "st"))
        d.dc_st_ready_i.value = int(idle and s1 is None)
        hit = s1 is not None and s1[2]
        d.dc_resp_hit_i.value = int(hit and s1[0] == "ld")
        d.dc_resp_data_i.value = s1[3] if s1 and s1[0] == "ld" else 0
        d.dc_store_done_i.value = int(s1 is not None and s1[0] == "st")
        await settle()
        if s1 and s1[0] == "ld" and not hit and not u(d.dc_s1_kill_o):
            s.busy = s.rng.randrange(2, 12)
        elif s.busy:
            s.busy -= 1
        s.s1 = None
        if u(d.dc_req_valid_o):
            a = u(d.dc_req_addr_o) << 2
            if u(d.dc_req_we_o):
                w, be = u(d.dc_req_wdata_o), u(d.dc_req_be_o)
                for i in range(4):
                    if be >> i & 1:
                        s.mem[a + i] = (w >> (8 * i)) & 0xFF
                s.s1 = ("st", a, True, 0)
            else:
                s.s1 = ("ld", a, s.rng.random() >= s.p_miss, s.rd(s.mem, a, 4))

        # ---- results ----
        if u(d.st_done_o):
            next(o for o in s.ops if o.tag == u(d.st_rob_o)).done = True
        exc = unpack(EXC, u(d.exc_o))
        assert not exc["valid"]
        wb = unpack(WB, u(d.wb_o))
        if wb["valid"]:
            o = next((o for o in s.ops if o.tag == wb["rob"] and not o.store), None)
            if o is not None:                   # it may have been killed meanwhile
                assert not o.done, "a load finished twice"
                assert wb["data"] == s.want(o), \
                    f"load [{o.addr:#x}] f3 {o.f3}: {wb['data']:#x}, want {s.want(o):#x}"
                o.done, o.value = True, wb["data"]

        # ---- advance ----
        for o in s.ops[:commit]:
            assert o.done
            if o.store:
                for i in range(nbytes(o.f3)):
                    s.arch[o.addr + i] = (o.data >> (8 * i)) & 0xFF
        s.ops = s.ops[commit:]
        for c, (n, l, q) in s.saved.items():
            s.saved[c] = (n - commit, l, q)
        if br:
            c, wrong = br
            n, l, q = s.saved.pop(c)
            if wrong:
                s.ops, s.lq, s.sq = s.ops[:n], l, q
            for o in s.ops:
                o.mask = o.mask - {c}
        if flush:
            s.lq = (s.lq - sum(not o.store for o in s.ops)) % 8
            s.sq = (s.sq - sum(o.store for o in s.ops)) % 8
            s.ops = []
            s.saved = {}
        await tick(d)

    async def until_done(s, op, limit=60):
        for n in range(limit):
            if op.done:
                return n
            await s.cycle()
        raise AssertionError("never finished")


async def bench(dut, **kw):
    await start(dut, **IDLE)
    return Bench(dut, **kw)


@cocotb.test()
async def forwards_from_the_youngest(dut):
    b = await bench(dut)
    s0, s1, ld = Op(1, SW, 0x100, 0x11111111), Op(1, SW, 0x100, 0x22222222), Op(0, LW, 0x100)
    await b.cycle([s0, s1])
    await b.cycle([ld])
    for o in (s1, s0, ld):
        await b.cycle(agu=o)
    await b.until_done(ld)
    assert ld.value == 0x22222222


@cocotb.test()
async def younger_store_is_not_seen(dut):
    b = await bench(dut)
    ld, st = Op(0, LW, 0x100), Op(1, SW, 0x100, 0xDEAD0000)
    await b.cycle([ld, st])
    await b.cycle(agu=st)
    await b.cycle(agu=ld)
    await b.until_done(ld)
    assert ld.value == b.rd({}, 0x100, 4)


@cocotb.test()
async def unknown_address_blocks(dut):
    b = await bench(dut)
    st, ld = Op(1, SW, 0x200, 5), Op(0, LW, 0x100)
    await b.cycle([st, ld])
    await b.cycle(agu=ld)
    for _ in range(20):
        await b.cycle()
    assert not ld.done, "the load passed a store without an address"
    await b.cycle(agu=st)
    await b.until_done(ld)


@cocotb.test()
async def every_overlap(dut):
    """Each store size at each offset against each load size at each offset.
    Partly covered loads must wait until the store is in the cache."""
    b = await bench(dut)
    for sf in (SB, SH, SW):
        for so in range(0, 4, nbytes(sf)):
            for lf in (LB, LH, LW, LBU, LHU):
                for lo in range(0, 4, nbytes(lf)):
                    st = Op(1, sf, 0x300 + so, 0x8182C384 | so)
                    ld = Op(0, lf, 0x300 + lo)
                    await b.cycle([st, ld])
                    await b.cycle(agu=ld)
                    await b.cycle(agu=st)
                    s_b = set(range(so, so + nbytes(sf)))
                    l_b = set(range(lo, lo + nbytes(lf)))
                    if s_b & l_b and not l_b <= s_b:
                        for _ in range(10):
                            await b.cycle()
                        assert not ld.done, "partly covered load did not wait"
                    await b.cycle(commit=1)
                    await b.until_done(ld)
                    await b.cycle(commit=1)
                    for _ in range(4):
                        await b.cycle()


@cocotb.test()
async def random_programs(dut):
    rng = random.Random(7)
    b = await bench(dut, rng=rng, p_miss=0.2)
    seen = dict(kill=0, flush=0, full=0)
    for cyc in range(30000):
        # few words, so that most loads meet a store
        n_l, n_s = u(dut.lq_free_o), u(dut.sq_free_o)
        flush = rng.random() < 0.003
        br = None
        if not flush and b.saved and rng.random() < 0.1:
            c = rng.choice(list(b.saved))
            wrong = rng.random() < 0.4
            br = (c, wrong)
        disp, save = [], None
        if not flush and not (br and br[1]):
            for _ in range(rng.randrange(3)):
                st = rng.random() < 0.5
                if (n_s if st else n_l) == 0:
                    continue
                if st:
                    n_s -= 1
                else:
                    n_l -= 1
                f3 = rng.choice((SB, SH, SW)) if st else rng.choice((LB, LH, LW, LBU, LHU))
                a = 0x100 + 4 * rng.randrange(3) + rng.randrange(0, 4, nbytes(f3))
                o = Op(int(st), f3, a, rng.getrandbits(32))
                o.mask = set(b.saved) - ({br[0]} if br else set())
                disp.append(o)
            ids = [c for c in range(CKPTS) if c not in b.saved]
            if ids and rng.random() < 0.1 and len(disp) == 2:
                save = ids[0]
        kill_from = b.saved[br[0]][0] if br and br[1] else len(b.ops)
        ready = [] if flush else [o for o in b.ops[:kill_from] if not o.agu]
        agu = rng.choice(ready) if ready and rng.random() < 0.7 else None
        commit = 0
        # nothing commits past an unresolved branch
        bound = min([v[0] for v in b.saved.values()], default=1 << 30)
        while commit < 2 and commit < min(len(b.ops), bound) and b.ops[commit].done \
                and rng.random() < 0.6:
            commit += 1
        # masks of a killing branch cover everything younger than it
        if br and br[1]:
            n = b.saved[br[0]][0]
            assert all(br[0] in o.mask for o in b.ops[n:])
            for c in [c for c, v in b.saved.items() if c != br[0] and br[0] in v_older.get(c, ())]:
                del b.saved[c]
            seen["kill"] += 1
        if save is not None:
            v_older[save] = set(b.saved) - ({br[0]} if br else set())
        seen["flush"] += flush
        seen["full"] += n_l == 0 or n_s == 0
        await b.cycle(disp, agu, commit, br, save, flush)
    assert all(v > 20 for v in seen.values()), seen


v_older = {}        # checkpoint -> the checkpoints that were live when it was taken


def test_lsu():
    run("lsu", "test_unit_lsu", ["lsu/lsu.sv"])
