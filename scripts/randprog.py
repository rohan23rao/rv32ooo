#!/usr/bin/env python3
"""Random programs aimed at the places where an out-of-order core breaks.

    randprog.py SEED > prog.S

Each program picks a personality from its seed: how few registers it uses,
how dense its branches are, how much of it is memory, multiply, divide or
exceptions. What they have in common:

  - long dependence chains through a handful of registers
  - loads and stores of every size on a few overlapping bytes, and on
    addresses that map to the same cache line
  - branches on values that are not known early (a load, a divide), with
    divides, stores and exceptions in their shadow
  - calls, returns and indirect jumps, so that the return stack and the
    BTB are wrong some of the time

Every loop has a counter of its own that nothing else writes, and every
branch out of a block goes forward, so every program ends.
"""
import random
import sys

ALU_RR = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
ALU_RI = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SHIFTS = ["slli", "srli", "srai"]
MULS = ["mul", "mulh", "mulhsu", "mulhu"]
DIVS = ["div", "divu", "rem", "remu"]
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4)]
STORES = [("sb", 1), ("sh", 2), ("sw", 4)]

POOL = ["a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "t2", "t3", "t4", "t5", "s2", "s3"]
# s0, s1: data pointers. s4..s7: loop counters. s8, s9: saved return
# addresses. t0, t1, sp: trap handler. gp: exit code. t6: scratch
BASES = ["s0", "s1"]


class Gen:
    def __init__(self, seed):
        r = self.r = random.Random(seed)
        self.out = []
        self.n = 0
        self.regs = r.sample(POOL, r.choice([2, 3, 4, 6, 8, 14]))
        self.last = self.regs[0]
        self.chain = r.choice([0.2, 0.5, 0.8, 0.95])
        self.span = r.choice([4, 8, 16, 64])       # bytes the accesses share
        self.alias = r.random() < 0.4              # also lines that conflict
        self.mis = r.choice([0, 0, 0.02, 0.1])     # misaligned accesses
        w = lambda lo, hi: r.uniform(lo, hi)
        self.weights = {
            "alu": w(1, 6), "load": w(0.5, 5), "store": w(0.5, 5),
            "mul": r.choice([0, 0.3, 2]), "div": r.choice([0, 0.2, 1]),
            "branch": w(0.5, 5), "slow_branch": r.choice([0, 0.5, 1.5]),
            "exc": r.choice([0, 0, 0.05, 0.3]), "csr": r.choice([0, 0.03, 0.2]),
            "call": r.choice([0, 0.1, 0.5]), "indirect": r.choice([0, 0.1, 0.4]),
            "fill": r.choice([0, 0, 0.1, 0.4]), "late": r.choice([0, 0.2, 1]),
        }
        self.depth = 0

    def emit(self, s):
        self.out.append("        " + s)

    def label(self, l):
        self.out.append(l + ":")

    def new(self):
        self.n += 1
        return f"L{self.n}"

    def src(self):
        if self.r.random() < self.chain:
            return self.last
        return self.r.choice(self.regs + ["zero"])

    def dst(self):
        d = self.r.choice(self.regs)
        if self.r.random() < 0.02:
            return "zero"
        self.last = d
        return d

    def addr(self, size):
        off = self.r.randrange(self.span)
        if self.r.random() >= self.mis:
            off -= off % size
        base = self.r.choice(BASES)
        if self.alias and self.r.random() < 0.3:
            return off, "s10" if base == "s0" else "s11"
        return off, base

    # ---- one instruction or a small idiom ----
    def alu(self):
        r = self.r
        a, b = self.src(), self.src()
        k = r.random()
        if k < 0.5:
            self.emit(f"{r.choice(ALU_RR)} {self.dst()}, {a}, {b}")
        elif k < 0.8:
            self.emit(f"{r.choice(ALU_RI)} {self.dst()}, {a}, {r.randrange(-2048, 2048)}")
        elif k < 0.92:
            self.emit(f"{r.choice(SHIFTS)} {self.dst()}, {a}, {r.randrange(32)}")
        elif k < 0.97:
            self.emit(f"lui {self.dst()}, {r.randrange(1 << 20)}")
        else:
            self.emit(f"auipc {self.dst()}, {r.randrange(1 << 20)}")

    def load(self):
        op, size = self.r.choice(LOADS)
        off, base = self.addr(size)
        self.emit(f"{op} {self.dst()}, {off}({base})")

    def store(self):
        op, size = self.r.choice(STORES)
        v = self.src()
        off, base = self.addr(size)
        if self.r.random() < 0.15:
            # an address that arrives late
            self.emit(f"mul t6, {self.r.choice(self.regs)}, zero")
            self.emit(f"add t6, t6, {base}")
            base = "t6"
        self.emit(f"{op} {v}, {off}({base})")
        if self.r.random() < 0.4:
            # and a load that overlaps it
            lop, lsize = self.r.choice(LOADS)
            o2 = max(0, off + self.r.choice([-2, -1, 0, 0, 0, 1, 2]))
            o2 -= o2 % lsize
            self.emit(f"{lop} {self.dst()}, {o2}({base})")

    def mul(self):
        a, b = self.src(), self.src()
        self.emit(f"{self.r.choice(MULS)} {self.dst()}, {a}, {b}")

    def div(self):
        a, b = self.src(), self.src()
        self.emit(f"{self.r.choice(DIVS)} {self.dst()}, {a}, {b}")

    def exc(self):
        k = self.r.randrange(6)
        if k == 0:
            self.emit("ecall")
        elif k == 1:
            self.emit("ebreak")
        elif k == 2:
            self.emit(".word 0xffffffff")
        elif k == 3:
            self.emit(f"lw {self.dst()}, 2(s0)")
        elif k == 4:
            self.emit(f"sh {self.src()}, 1(s1)")
        else:
            self.emit(f"jalr {self.dst()}, 2(s0)")

    def csr(self):
        k = self.r.randrange(7)
        d = self.dst()
        if k == 0:
            self.emit(f"csrr {d}, mcycle")
            # a cycle count must not reach an address or a branch forever
            self.emit(f"andi {d}, {d}, 0")
        elif k == 1:
            self.emit(f"csrr {d}, minstret")
        elif k == 2:
            self.emit(f"csrrw {d}, mtval, {self.src()}")
        elif k == 3:
            self.emit(f"csrrs {d}, mtval, {self.src()}")
        elif k == 4:
            self.emit(f"csrrci {d}, mtval, {self.r.randrange(32)}")
        elif k == 5:
            self.emit(f"csrrw {d}, mepc, {self.src()}")
        else:
            self.emit(f"csrrs {d}, mstatus, zero")

    def shadow(self, lo=1, hi=6):
        for _ in range(self.r.randint(lo, hi)):
            self.simple()

    def branch(self):
        l = self.new()
        self.emit(f"{self.r.choice(BRANCHES)} {self.src()}, {self.src()}, {l}")
        self.shadow(0, 5)
        self.label(l)

    def slow_branch(self):
        """The condition comes from a divide or a load; the shadow is busy."""
        r = self.r
        l = self.new()
        c = r.choice(self.regs)
        if r.random() < 0.5:
            self.emit(f"{r.choice(DIVS)} {c}, {self.src()}, {self.src()}")
        else:
            off, base = self.addr(4)
            self.emit(f"lw {c}, {off - off % 4}({base})")
        if r.random() < 0.5:
            self.emit(f"andi {c}, {c}, 1")
        self.last = c
        self.emit(f"{r.choice(['beqz', 'bnez', 'bltz'])} {c}, {l}")
        for _ in range(r.randint(1, 5)):
            r.choice([self.div, self.store, self.load, self.alu, self.exc, self.branch])()
        self.label(l)

    def call(self):
        f = self.r.randrange(4)
        if self.r.random() < 0.6:
            self.emit(f"call f{f}")
        else:
            self.emit(f"la t6, f{f}")
            self.emit("jalr ra, t6, 0")

    def indirect(self):
        """Jump to one of four places, picked by data."""
        r = self.r
        t, end = self.new(), self.new()
        c = self.src()
        self.emit(f"andi t6, {c}, 3")
        self.emit("slli t6, t6, 3")
        d = r.choice([x for x in POOL if x not in self.regs] or ["s2"])
        if d in self.regs:
            return
        self.emit(f"la {d}, {t}")
        self.emit(f"add t6, t6, {d}")
        self.emit("jr t6")
        self.label(t)
        for i in range(4):
            self.emit(f"addi {self.dst()}, {self.src()}, {i + 1}")
            self.emit(f"j {end}" if i < 3 else "nop")
        self.label(end)

    def fill(self):
        """Something slow at the head and enough behind it to fill the
        reorder buffer and use up the free list."""
        r = self.r
        k = r.random()
        if k < 0.25:
            # a misaligned access through a pointer that misses the cache:
            # the lines at s0 + 128 and s11 + 128 share a set
            self.emit("sw s0, 128(s11)")
            self.emit(f"lw {self.dst()}, 128(s0)")
            self.emit("lw t6, 128(s11)")
            self.emit(f"lw {self.dst()}, 1(t6)")
            slow = "t6"
        else:
            slow = self.dst()
            self.emit(f"{r.choice(DIVS)} {slow}, {self.src()}, {self.src()}")
        if 0.25 <= k < 0.5:
            # a trap that has to wait for it
            self.emit(f"andi t6, {slow}, 4")
            self.emit("add t6, t6, s0")
            self.emit(f"lw {self.dst()}, 1(t6)")
        elif 0.5 <= k < 0.65:
            self.emit(r.choice(["ecall", ".word 0xffffffff"]))
        # fences take no issue-queue entry, so they fill the reorder buffer
        # even when nothing behind the slow one can issue
        fences = r.choice([0, 0, 0.7])
        for _ in range(r.randint(20, 45)):
            d = r.choice(self.regs)
            if r.random() < fences:
                self.emit("fence")
            elif r.random() < 0.9:
                self.emit(f"{r.choice(ALU_RI)} {d}, {r.choice(self.regs)}, {r.randrange(64)}")
            else:
                self.branch()

    def late(self):
        """A divide, and next to it a chain that ends at about the same time:
        multiplies behind a load, or a branch or trap older than the divide."""
        r = self.r
        c, d = r.choice(self.regs), r.choice(POOL)
        off, base = self.addr(4)
        load = f"lw {c}, {off - off % 4}({base})"
        k = r.randrange(3)
        if k == 0:
            n = r.randint(3, 7)
            if r.random() < 0.5:
                # the load misses: the second line takes the first one's place
                self.emit(f"lw {c}, 128(s11)")
                self.emit(f"lw {c}, 128(s0)")
                load = f"lw {c}, 128(s11)"
                n = r.randint(1, 5)
            self.emit(f"{r.choice(DIVS)} {d}, {self.src()}, {self.src()}")
            if r.random() < 0.7:
                self.emit(load)
            for _ in range(n):
                self.emit(f"{r.choice(MULS)} {c}, {c}, {r.choice(self.regs)}")
        else:
            l = self.new()
            self.emit(load)
            for _ in range(r.randint(0, 4)):
                self.emit(f"mul {c}, {c}, {c}")
            self.emit(f"{r.choice(BRANCHES)} {c}, zero, {l}" if k == 1 else "ecall")
            self.emit(f"{r.choice(DIVS)} {d}, {self.src()}, {self.src()}")
            self.shadow(0, 3)
            self.label(l)
        self.last = c

    def simple(self):
        k = self.r.choices(["alu", "load", "store", "mul", "div"],
                           [self.weights[x] for x in ("alu", "load", "store", "mul", "div")])[0]
        getattr(self, k)()

    def block(self, n):
        for _ in range(n):
            k = self.r.choices(list(self.weights), list(self.weights.values()))[0]
            getattr(self, k)()

    def loop(self):
        cnt = f"s{4 + self.depth}"
        self.depth += 1
        top = self.new()
        self.emit(f"li {cnt}, {self.r.choice([2, 3, 5, 9, 17] if self.depth == 1 else [2, 3, 4])}")
        self.label(top)
        self.block(self.r.randint(3, 14))
        if self.depth < 3 and self.r.random() < 0.35:
            self.loop()
        self.block(self.r.randint(0, 6))
        self.emit(f"addi {cnt}, {cnt}, -1")
        self.emit(f"bnez {cnt}, {top}")
        self.depth -= 1

    def function(self, i):
        """f0 is a leaf; the others may call a lower one."""
        self.label(f"f{i}")
        saved = {1: "s8", 2: "s9"}.get(i)
        self.shadow(1, 4)
        if saved and self.r.random() < 0.8:
            self.emit(f"mv {saved}, ra")
            self.emit(f"call f{i - 1}")
            self.shadow(0, 3)
            self.emit(f"mv ra, {saved}")
        self.emit("ret")

    def program(self):
        r = self.r
        self.out.append('#include "trap_env.h"')
        self.label("main")
        self.emit("la s0, data")
        self.emit(f"addi s1, s0, {r.choice([0, 4, 32, 64])}")
        self.emit("li t6, 4096")
        self.emit("add s10, s0, t6")
        self.emit("add s11, s10, t6")
        for x in POOL:
            self.emit(f"li {x}, {r.choice([r.getrandbits(32), r.randrange(8), 0xffffffff, 0x80000000])}")
        for _ in range(r.randint(4, 9)):
            r.choice([self.loop, self.loop, lambda: self.block(r.randint(5, 25))])()
        # read back what the stores left
        for base in ("s0", "s1", "s10", "s11"):
            for o in range(0, 32, 4):
                self.emit(f"lw a0, {o}({base})")
        self.emit("lw a1, trap_count")
        self.emit("j pass")
        for i in range(4):
            self.function(i)
        self.out.append("        .data\n        .align 6\ndata:")
        for _ in range(48):
            self.emit(f".word {r.choice([r.getrandbits(32), r.randrange(4), 0])}")
        self.out.append("        .bss\n        .space 12288\n        .text")
        return "\n".join(self.out) + "\n"


def generate(seed):
    return Gen(seed).program()


if __name__ == "__main__":
    sys.stdout.write(generate(int(sys.argv[1])))
