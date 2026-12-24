"""bpred and ras: learning, history, aliasing, and the return stack against a
Python list with speculative repair."""
import random

import cocotb

from runner import run
from tbutil import cat, settle, split, start, tick, u

IDLE = dict(grp_i=0, ghr_i=0, btb_we_i=0, btb_pc_i=0, btb_tgt_i=0, btb_cond_i=0,
            pht_we_i=0, pht_bank_i=0, pht_idx_i=0, pht_taken_i=0)
BASE = 0x80000000 >> 2


async def look(dut, pc, ghr=0):
    dut.grp_i.value, dut.ghr_i.value = pc >> 1, ghr
    await settle()
    s = pc & 1
    return ((u(dut.hit_o) >> s) & 1, (u(dut.taken_o) >> s) & 1,
            split(u(dut.tgt_o), 30, 2)[s], u(dut.pht_idx_o))


async def btb(dut, pc, tgt, cond):
    dut.btb_we_i.value, dut.btb_pc_i.value = 1, pc
    dut.btb_tgt_i.value, dut.btb_cond_i.value = tgt, cond
    await tick(dut)
    dut.btb_we_i.value = 0


async def train(dut, pc, idx, taken):
    dut.pht_we_i.value, dut.pht_bank_i.value = 1, pc & 1
    dut.pht_idx_i.value, dut.pht_taken_i.value = idx, taken
    await tick(dut)
    dut.pht_we_i.value = 0


@cocotb.test()
async def btb_and_counters(dut):
    if dut._name != "bpred":
        return
    await start(dut, **IDLE)
    for slot in (0, 1):
        pc = BASE + 0x40 + slot
        assert (await look(dut, pc))[0] == 0
        await btb(dut, pc, BASE + 0x99, 1)
        hit, taken, tgt, idx = await look(dut, pc)
        assert (hit, taken, tgt) == (1, 1, BASE + 0x99)     # reset to weakly taken
        for want in (0, 0, 0):
            await train(dut, pc, idx, 0)
            assert (await look(dut, pc))[1] == want
        # saturated: one taken does not flip it, two do
        await train(dut, pc, idx, 1)
        assert (await look(dut, pc))[1] == 0
        await train(dut, pc, idx, 1)
        assert (await look(dut, pc))[1] == 1
        # an unconditional jump ignores the counter
        for _ in range(3):
            await train(dut, pc, idx, 0)
        await btb(dut, pc, BASE + 0x77, 0)
        assert (await look(dut, pc))[1:3] == (1, BASE + 0x77)
        # same set, other tag
        assert (await look(dut, pc + (1 << 6)))[0] == 0


@cocotb.test()
async def history_separates(dut):
    """An alternating branch is learnt: each history has its own counter."""
    if dut._name != "bpred":
        return
    await start(dut, **IDLE)
    pc, ghr, wrong = BASE + 0x100, 0, 0
    await btb(dut, pc, BASE, 1)
    for i in range(200):
        _, taken, _, idx = await look(dut, pc, ghr)
        assert idx == ((pc >> 1) & 0x7F) ^ ghr
        want = i & 1
        if i >= 40:
            wrong += taken != want
        await train(dut, pc, idx, want)
        ghr = ((ghr << 1) | want) & 0x7F
    assert wrong == 0


@cocotb.test()
async def return_stack(dut):
    if dut._name != "ras":
        return
    await start(dut, push_i=0, pop_i=0, push_pc_i=0, restore_i=0, restore_ptr_i=0,
                restore_top_i=0)
    rng = random.Random(5)
    stack, ptr = [BASE] * 8, 0
    saved = []
    for _ in range(5000):
        r = rng.random()
        push, pop = r < 0.4, 0.4 <= r < 0.8
        rest = r >= 0.95 and saved
        val = rng.getrandbits(30)
        dut.push_i.value, dut.pop_i.value, dut.push_pc_i.value = int(push), int(pop), val
        dut.restore_i.value = int(bool(rest))
        if rest:
            rp, rt = rng.choice(saved)
            dut.restore_ptr_i.value, dut.restore_top_i.value = rp, rt
        await settle()
        assert (u(dut.ptr_o), u(dut.top_o)) == (ptr, stack[ptr])
        if rest:
            ptr = rp
            stack[ptr] = rt
        elif push:
            ptr = (ptr + 1) % 8
            stack[ptr] = val
        elif pop:
            ptr = (ptr - 1) % 8
        if not rest:
            assert (u(dut.ptr_after_o), u(dut.top_after_o)) == (ptr, stack[ptr])
        saved = (saved + [(ptr, stack[ptr])])[-4:]
        await tick(dut)


def test_bpred():
    run("bpred", "test_unit_predictor", ["frontend/bpred.sv"])


def test_ras():
    run("ras", "test_unit_predictor", ["frontend/ras.sv"])
