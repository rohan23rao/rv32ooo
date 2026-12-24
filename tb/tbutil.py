"""Clocking and packed-struct helpers for the unit tests.

Inputs change on the falling edge and outputs are read 1 ns later, so a test
sees one settled picture per cycle.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, Timer

NPHYS, PREG_W, ROB_W, LQ_W, SQ_W, CKPT_W, CKPTS = 64, 6, 5, 3, 3, 2, 4

# most significant first, as in ooo_pkg.sv
IQ_UOP = [("fu", 3), ("alu_op", 4), ("funct3", 3), ("pc", 30), ("imm", 32), ("op1_pc", 1),
          ("op2_imm", 1), ("is_jalr", 1), ("pred_taken", 1), ("pred_tgt", 30), ("ckpt", CKPT_W),
          ("wr", 1), ("pd", PREG_W), ("ps1", PREG_W), ("ps2", PREG_W), ("rob", ROB_W),
          ("lq", LQ_W), ("sq", SQ_W)]
BR_RES = [("valid", 1), ("mispredict", 1), ("ckpt", CKPT_W), ("rob", ROB_W), ("target", 30),
          ("is_jalr", 1), ("taken", 1), ("pc", 30), ("br_tgt", 30)]
WAKE = [("valid", 1), ("pd", PREG_W)]
WB = [("valid", 1), ("wr", 1), ("pd", PREG_W), ("rob", ROB_W), ("data", 32)]
EXC = [("valid", 1), ("rob", ROB_W), ("cause", 4), ("tval", 32)]
COMMIT = [("valid", 1), ("wr", 1), ("rd", 5), ("pd", PREG_W), ("pd_old", PREG_W),
          ("is_ld", 1), ("is_st", 1)]
FU = dict(ALU=0, BR=1, CSR=2, MUL=3, DIV=4, LD=5, ST=6, NONE=7)


def width(fields):
    return sum(w for _, w in fields)


def pack(fields, **kv):
    v = 0
    for n, w in fields:
        x = kv.pop(n, 0)
        assert 0 <= x < (1 << w), (n, x)
        v = (v << w) | x
    assert not kv, kv
    return v


def unpack(fields, v):
    out = {}
    for n, w in reversed(fields):
        out[n] = v & ((1 << w) - 1)
        v >>= w
    return out


def cat(items, w):
    """Element 0 in the low bits, like a packed array."""
    v = 0
    for i, x in enumerate(items):
        v |= x << (i * w)
    return v


def split(v, w, n):
    return [(v >> (i * w)) & ((1 << w) - 1) for i in range(n)]


def u(sig):
    return int(sig.value)


async def start(dut, **zero):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in zero:
        getattr(dut, n).value = zero[n]
    dut.rst_n.value = 0
    for _ in range(3):
        await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def settle():
    await Timer(1, unit="ns")


async def tick(dut):
    await FallingEdge(dut.clk)
