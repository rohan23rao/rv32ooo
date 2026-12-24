"""Turn a mapped netlist into the table tb/harness/gate_sim.cpp reads, and the
counts it returns into a SAIF file for OpenSTA."""
import itertools
import json
import os
import re
import subprocess

YOSYS = "yosys"


def lib_functions(lib):
    """{cell: ([inputs], {output: function})}"""
    cells, cell, pin = {}, None, None
    for line in open(lib, errors="replace"):
        m = re.match(r"\s*cell\s*\(\s*\"?(\w+)", line)
        if m:
            cell = cells.setdefault(m.group(1), ([], {}))
            pin = None
            continue
        if cell is None:
            continue
        m = re.match(r"\s*pin\s*\(\s*\"?(\w+)", line)
        if m:
            pin = m.group(1)
        elif pin and re.match(r"\s*direction\s*:\s*\"?input", line):
            cell[0].append(pin)
        else:
            m = re.match(r'\s*function\s*:\s*"(.*)"', line)
            if m and pin:
                cell[1][pin] = m.group(1)
    return cells


def truth(inputs, func):
    e = func.replace("!", " not ").replace("*", " and ").replace("+", " or ")
    code = compile(e.strip(), "f", "eval")
    tt = 0
    for v in itertools.product((0, 1), repeat=len(inputs)):
        if eval(code, dict(zip(inputs, v))):
            tt |= 1 << sum(b << i for i, b in enumerate(v))
    return tt


class Netlist:
    def __init__(self, path, lib, work):
        js = os.path.join(work, "netlist.json")
        subprocess.run([YOSYS, "-q", "-p", f"read_verilog {path}; write_json {js}"], check=True)
        m = json.load(open(js))["modules"]["ooo_top"]
        os.remove(js)
        self.cells = m["cells"]
        self.ports = {k: v["bits"] for k, v in m["ports"].items()}
        self.lib = lib_functions(lib)
        self._build()

    @staticmethod
    def _bit(b):
        return {"0": 0, "1": 1, "x": 0, "z": 0}.get(b, b)

    def _build(self):
        bit = self._bit
        kinds, driver = {}, {}
        tts = {}
        for name, c in self.cells.items():
            t = c["type"]
            if t.startswith("sram_1rw"):
                kinds[name] = "sram"
            elif t.startswith("DFF"):
                kinds[name] = "ff"
            elif t.startswith("ICG"):
                kinds[name] = "icg"
                driver[c["connections"]["GCLK"][0]] = name
            else:
                ins, outs = self.lib[t]
                if not outs:              # tap and fill cells
                    kinds[name] = "none"
                    continue
                kinds[name] = "comb"
                if t not in tts:
                    tts[t] = {o: truth(ins, f) for o, f in outs.items()}
                for o in outs:
                    if c["connections"].get(o):
                        driver[c["connections"][o][0]] = name
        clk = self.ports["clk"][0]

        # clock paths: buffers and gates between the clk port and a clock pin
        self.domains, self.clock_nets, self.icg_dom = [()], {clk: 0}, {}

        def domain(net):
            if net in self.clock_nets:
                return self.clock_nets[net]
            n = driver[net]
            c = self.cells[n]
            if kinds[n] == "icg":
                up = domain(c["connections"]["CLK"][0])
                key = self.domains[up] + (bit(c["connections"]["ENA"][0]),)
                if key not in self.domains:
                    self.domains.append(key)
                d = self.domains.index(key)
            else:
                ins, outs = self.lib[c["type"]]
                if len(ins) != 1:
                    raise SystemExit(f"{n}: logic on the clock")
                d = domain(c["connections"][ins[0]][0])
                kinds[n] = "clock"
            self.clock_nets[net] = d
            return d

        flops, srams = [], []
        for name, c in self.cells.items():
            p = c["connections"]
            if kinds[name] == "ff":
                q = "QN" if p.get("QN") else "Q"
                if not p.get(q):
                    continue
                flops.append((bit(p["D"][0]), p[q][0], bit(p["RESETN"][0]) if "RESETN" in p else 1,
                              domain(p["CLK"][0]), int(q == "QN"),
                              bit(p["SETN"][0]) if "SETN" in p else 1))
            elif kinds[name] == "sram":
                domain(p["clk"][0])
                w, d = map(int, re.match(r"sram_1rw_D(\d+)_W(\d+)", c["type"]).groups()[::-1])
                srams.append((w, d, bit(p["en_i"][0]), bit(p["we_i"][0]),
                              *[[bit(b) for b in p[k]] for k in ("addr_i", "wdata_i", "wmask_i", "rdata_o")]))
        self.kinds = kinds

        gates, indeg, users = {}, {}, {}
        for name, c in self.cells.items():
            if kinds[name] != "comb":
                continue
            ins, outs = self.lib[c["type"]]
            iv = [bit(c["connections"][i][0]) for i in ins]
            gates[name] = (iv, [(tts[c["type"]][o], c["connections"][o][0])
                                for o in outs if c["connections"].get(o)])
            deps = {driver[i] for i in iv if i in driver and kinds.get(driver[i]) == "comb"}
            indeg[name] = len(deps)
            for d in deps:
                users.setdefault(d, []).append(name)
        order = [n for n in gates if not indeg[n]]
        for n in order:
            for u in users.get(n, ()):
                indeg[u] -= 1
                if not indeg[u]:
                    order.append(u)
        if len(order) != len(gates):
            raise SystemExit("combinational loop in the netlist")
        self.gates = [(tt, (iv + [0] * 6)[:6], o) for n in order for iv, os_ in [gates[n]] for tt, o in os_]
        self.flops, self.srams = flops, srams
        self.nets = 1 + max(b for c in self.cells.values() for v in c["connections"].values()
                            for b in v if isinstance(b, int))

    def write(self, path):
        def lst(x):
            return f"{len(x)} " + " ".join(str(self._bit(b)) for b in x) + "\n"
        P = self.ports
        with open(path, "w") as f:
            f.write(f"{self.nets} {P['rst_n'][0]} {P['mem_req_ready_i'][0]} {P['mem_resp_valid_i'][0]}\n")
            f.write(lst(P["mem_resp_data_i"]))
            f.write(f"{P['mem_req_valid_o'][0]} {P['mem_req_we_o'][0]}\n")
            f.write(lst(P["mem_req_addr_o"]) + lst(P["mem_req_wdata_o"]))
            f.write(f"{len(self.domains)}\n" + "".join(lst(d) for d in self.domains))
            f.write(f"{len(self.gates)}\n")
            for tt, iv, o in self.gates:
                f.write(f"{tt:x} {' '.join(map(str, iv))} {o}\n")
            f.write(f"{len(self.flops)}\n" + "".join(" ".join(map(str, x)) + "\n" for x in self.flops))
            f.write(f"{len(self.srams)}\n")
            for w, d, en, we, *ls in self.srams:
                f.write(f"{w} {d} {en} {we}\n" + "".join(lst(x) for x in ls))

    def saif(self, counts, path, period_ns):
        """Activity on every cell pin. A clock net switches twice in every
        cycle in which its domain is enabled."""
        it = iter(open(counts))
        cycles = int(next(it))
        en = [int(next(it)) for _ in self.domains]
        act = [tuple(map(int, ln.split())) for ln in it]
        T = period_ns * 1000
        dur = round(cycles * T)

        def row(pin, b):
            if b in self.clock_nets:
                e = en[self.clock_nets[b]]
                t1, tc = e / 2, 2 * e
            elif b in ("x", "z"):
                return ""
            else:
                t1, tc = (cycles * int(b), 0) if isinstance(b, str) else act[b]
            hi = round(t1 * T)
            return f"  ({pin} (T0 {dur - hi}) (T1 {hi}) (TX 0) (TC {tc}))\n"

        with open(path, "w") as f:
            f.write('(SAIFILE\n(SAIFVERSION "2.0")\n(DIRECTION "backward")\n(DIVIDER / )\n'
                    f"(TIMESCALE 1 ps)\n(DURATION {dur})\n(INSTANCE ooo_top\n")
            for name, c in self.cells.items():
                rows = "".join(row(p if len(bits) == 1 else f"{p}\\[{i}\\]", b)
                               for p, bits in c["connections"].items() for i, b in enumerate(bits))
                f.write(f" (INSTANCE {name}\n (NET\n{rows} ))\n"
                        if rows else "")
            f.write("))\n")
        return cycles, en
