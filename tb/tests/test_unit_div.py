"""div: the RISC-V corner cases, random operands, and a kill at every cycle."""
import random

import cocotb

from runner import run
from tbutil import settle, start, tick, u

M = 0xFFFFFFFF
IDLE = dict(start_i=0, kill_i=0, funct3_i=0, a_i=0, b_i=0)


def s32(x):
    return x - (1 << 32) if x >> 31 else x


def ref(f3, a, b):
    if f3 & 1:                                       # unsigned
        q, r = (M, a) if b == 0 else (a // b, a % b)
    else:
        x, y = s32(a), s32(b)
        if y == 0:
            q, r = -1, x
        else:
            q = abs(x) // abs(y) * (1 if (x < 0) == (y < 0) else -1)
            r = x - q * y
    return (r if f3 & 2 else q) & M


async def begin(dut, f3, a, b):
    dut.start_i.value, dut.funct3_i.value, dut.a_i.value, dut.b_i.value = 1, f3, a, b
    await tick(dut)
    dut.start_i.value = 0


async def result(dut):
    n = 0
    while not u(dut.done_o):
        await tick(dut)
        n += 1
        assert n < 50, "no result"
    return u(dut.y_o), n


@cocotb.test()
async def values(dut):
    await start(dut, **IDLE)
    rng = random.Random(4)
    edge = [0, 1, 2, 3, M, M - 1, 1 << 31, (1 << 31) - 1, (1 << 31) + 1]
    cases = [(f, a, b) for f in (4, 5, 6, 7) for a in edge for b in edge]
    cases += [(rng.choice((4, 5, 6, 7)), rng.getrandbits(32),
               rng.getrandbits(rng.randrange(1, 33))) for _ in range(500)]
    for f, a, b in cases:
        await begin(dut, f, a, b)
        y, n = await result(dut)
        assert y == ref(f, a, b), f"f3 {f} {a:#x} / {b:#x}: {y:#x}, want {ref(f, a, b):#x}"
        assert n == 32


@cocotb.test()
async def killed_halfway(dut):
    """Kill after k cycles, start another at once: only the second finishes."""
    await start(dut, **IDLE)
    for k in range(0, 36):
        await begin(dut, 5, 1000, 7)
        for _ in range(k):
            await tick(dut)
        dut.kill_i.value = 1
        await tick(dut)
        dut.kill_i.value = 0
        await settle()
        assert not u(dut.done_o), f"killed after {k} cycles and still done"
        await begin(dut, 7, 1000, 9)
        y, _ = await result(dut)
        assert y == 1000 % 9


def test_div():
    run("div", "test_unit_div", ["exec/div.sv"])
