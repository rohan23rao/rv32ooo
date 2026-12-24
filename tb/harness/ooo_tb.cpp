// Runs one program on the core with Spike beside it.
//
// Every instruction the core retires is executed on Spike in the same call
// and compared: pc, instruction, destination register and value, memory
// address and data, and for a trap its cause and value. The first difference
// stops the run and prints the last 20 commits. There is no option to turn
// this off.
//
//   ooo_tb --elf prog.elf [--lat N] [--jitter N] [--seed N] [--max-cycles N]
//          [--stats out.json] [--cov out.txt] [--trace out.fst] [--log]
//
// Memory answers a read after --lat cycles, plus a random 0..jitter. With
// jitter it also stalls requests and leaves gaps between beats.

#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <map>
#include <memory>
#include <random>
#include <sstream>
#include <string>
#include <vector>

#include "Vooo_tb.h"
#include "verilated.h"
#if VM_TRACE_FST
#include "verilated_fst_c.h"
#endif

#include "riscv/cfg.h"
#include "riscv/processor.h"
#include "riscv/simif.h"

static const uint32_t MEM_BASE = 0x80000000u;
static const uint32_t MEM_SIZE = 4u << 20;

// ---------------------------------------------------------------- program
struct Elf {
  uint32_t tohost = 0, console = 0, roi = 0;
  bool load(const std::string& path, std::vector<uint8_t>& mem) {
    std::ifstream f(path, std::ios::binary);
    std::vector<uint8_t> b((std::istreambuf_iterator<char>(f)), {});
    if (b.size() < 52 || memcmp(b.data(), "\177ELF\1\1", 6)) return false;
    auto u32 = [&](size_t o) { uint32_t v; memcpy(&v, &b.at(o + 3) - 3, 4); return v; };
    auto u16 = [&](size_t o) { uint16_t v; memcpy(&v, &b.at(o + 1) - 1, 2); return v; };
    uint32_t phoff = u32(28), shoff = u32(32);
    for (int i = 0; i < u16(44); i++) {
      size_t p = phoff + i * u16(42);
      if (u32(p) != 1) continue;                      // PT_LOAD
      uint32_t off = u32(p + 4), pa = u32(p + 12), fsz = u32(p + 16);
      if (fsz == 0) continue;
      if (pa < MEM_BASE || pa - MEM_BASE + fsz > MEM_SIZE || off + fsz > b.size()) return false;
      memcpy(&mem[pa - MEM_BASE], &b[off], fsz);
    }
    for (int i = 0; i < u16(48); i++) {
      size_t s = shoff + i * u16(46);
      if (u32(s + 4) != 2) continue;                  // SHT_SYMTAB
      uint32_t off = u32(s + 16), size = u32(s + 20);
      uint32_t stroff = u32(shoff + u32(s + 24) * u16(46) + 16);
      for (uint32_t e = 0; e + 16 <= size; e += 16) {
        std::string n(reinterpret_cast<char*>(&b.at(stroff + u32(off + e))));
        if (n == "tohost") tohost = u32(off + e + 4);
        if (n == "console") console = u32(off + e + 4);
        if (n == "roi") roi = u32(off + e + 4);
      }
    }
    return tohost != 0;
  }
};

// ---------------------------------------------------------------- reference
class Reference : public simif_t {
 public:
  explicit Reference(const std::vector<uint8_t>& image) : mem(image) {
    cfg.isa = "rv32im_zicsr";
    cfg.priv = "m";
    cfg.pmpregions = 0;
    cfg.trigger_count = 0;
    cfg.hartids = {0};
    null = fopen("/dev/null", "w");
    proc.reset(new processor_t(cfg.isa, cfg.priv, &cfg, this, 0, false, null, std::cerr));
    harts[0] = proc.get();
    proc->enable_log_commits();
    proc->get_state()->pc = sext(MEM_BASE);
  }
  static reg_t sext(uint32_t v) { return (reg_t)(sreg_t)(int32_t)v; }
  char* addr_to_mem(reg_t a) override {
    uint32_t o = (uint32_t)a - MEM_BASE;
    return o < MEM_SIZE ? reinterpret_cast<char*>(&mem[o]) : nullptr;
  }
  bool mmio_load(reg_t, size_t, uint8_t*) override { return false; }
  bool mmio_store(reg_t, size_t, const uint8_t*) override { return false; }
  void proc_reset(unsigned) override {}
  const cfg_t& get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
  const char* get_symbol(uint64_t) override { return nullptr; }

  uint32_t pc() { return (uint32_t)proc->get_state()->pc; }
  uint32_t insn() { uint32_t v = 0; char* p = addr_to_mem(pc()); if (p) memcpy(&v, p, 4); return v; }
  void step() { proc->step(1); }
  state_t* st() { return proc->get_state(); }

  std::vector<uint8_t> mem;
  cfg_t cfg;
  std::unique_ptr<processor_t> proc;
  std::map<size_t, processor_t*> harts;
  FILE* null;
};

// ---------------------------------------------------------------- checker
struct Sim {
  Elf elf;
  std::unique_ptr<Reference> ref;
  std::deque<std::string> history;
  std::vector<std::pair<std::string, long long>> stats, cov;
  std::string console;
  bool log = false, failed = false, done = false;
  uint32_t exit_code = 0;
  int roi_event = 0;                 // 1: measured region starts, 2: ends
  bool roi_done = false;
  uint64_t commits = 0, traps = 0, last_commit_cycle = 0;

  void note(const char* fmt, ...) {
    char buf[256];
    va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof buf, fmt, ap); va_end(ap);
    if (log) printf("%s\n", buf);
    history.push_back(buf);
    if (history.size() > 20) history.pop_front();
  }
  void fail(const char* fmt, ...) {
    if (failed) return;
    failed = true;
    char buf[256];
    va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof buf, fmt, ap); va_end(ap);
    printf("MISMATCH after %llu commits: %s\n", (unsigned long long)commits, buf);
    printf("last commits, oldest first:\n");
    for (auto& h : history) printf("  %s\n", h.c_str());
  }
};
static Sim* S;

// The core and Spike count cycles differently, and Spike has none of the
// core's event counters. A read of one of these takes the core's value.
static bool reads_counter(uint32_t insn) {
  if ((insn & 0x7f) != 0x73 || ((insn >> 12) & 7) == 0) return false;
  uint32_t a = insn >> 20;
  return a == 0xB00 || a == 0xB80 || (a >= 0xB03 && a <= 0xB05);
}

extern "C" void dut_commit(int pc_, int insn_, svBit wr, int rd, int data_, svBit is_ld,
                           svBit is_st, int maddr_, int mdata_, int cycle) {
  if (S->failed || S->done) return;
  uint32_t pc = pc_, insn = insn_, data = data_, maddr = maddr_, mdata = mdata_;
  Reference& r = *S->ref;
  char tail[96] = "";
  if (wr) snprintf(tail, sizeof tail, " x%-2d=%08x", rd, data);
  if (is_ld || is_st) {
    size_t n = strlen(tail);
    snprintf(tail + n, sizeof tail - n, " %s[%08x]", is_st ? "st" : "ld", maddr);
    if (is_st) { n = strlen(tail); snprintf(tail + n, sizeof tail - n, "=%08x", mdata); }
  }
  S->note("%8d  %08x  %08x%s", cycle, pc, insn, tail);
  if (r.pc() != pc) return S->fail("pc is %08x, reference is at %08x", pc, r.pc());
  if (r.insn() != insn) return S->fail("instruction %08x, reference has %08x", insn, r.insn());
  r.step();
  S->commits++;
  S->last_commit_cycle = cycle;

  // destination
  uint32_t ref_rd = 0, ref_val = 0;
  for (auto& w : r.st()->log_reg_write)
    if ((w.first & 0xf) == 0 && (w.first >> 4) != 0) { ref_rd = w.first >> 4; ref_val = w.second.v[0]; }
  if (wr != (ref_rd != 0) || (wr && (uint32_t)rd != ref_rd))
    return S->fail("writes x%d, reference writes x%u", wr ? rd : 0, ref_rd);
  if (wr && data != ref_val) {
    if (!reads_counter(insn))
      return S->fail("x%d is %08x, reference has %08x", rd, data, ref_val);
    r.st()->XPR.write(rd, Reference::sext(data));
  }
  // memory
  auto& ml = r.st()->log_mem_read;
  auto& ms = r.st()->log_mem_write;
  if ((bool)is_ld != !ml.empty() || (bool)is_st != !ms.empty())
    return S->fail("load %d store %d, reference load %zu store %zu", is_ld, is_st, ml.size(), ms.size());
  if (is_ld && (uint32_t)std::get<0>(ml[0]) != maddr)
    return S->fail("load address %08x, reference %08x", maddr, (uint32_t)std::get<0>(ml[0]));
  if (is_st) {
    uint32_t a = std::get<0>(ms[0]), d = std::get<1>(ms[0]);
    int bytes = std::get<2>(ms[0]);
    uint32_t mask = bytes == 4 ? ~0u : ((1u << (8 * bytes)) - 1);
    if (a != maddr || ((d ^ mdata) & mask))
      return S->fail("store [%08x]=%08x, reference [%08x]=%08x", maddr, mdata & mask, a, d & mask);
    if (maddr == S->elf.console) S->console.push_back((char)mdata);
    if (maddr == S->elf.roi && S->elf.roi) S->roi_event = mdata & 3;
    if (maddr == S->elf.tohost && mdata != 0) { S->done = true; S->exit_code = mdata; }
  }
}

extern "C" void dut_trap(int pc_, int cause, int tval_, int cycle) {
  if (S->failed || S->done) return;
  uint32_t pc = pc_, tval = tval_;
  Reference& r = *S->ref;
  S->note("%8d  %08x  trap cause %d tval %08x", cycle, pc, cause, tval);
  if (r.pc() != pc) return S->fail("trap at pc %08x, reference is at %08x", pc, r.pc());
  uint32_t vec = (uint32_t)r.st()->mtvec->read() & ~3u;
  r.step();
  S->traps++;
  S->last_commit_cycle = cycle;
  if (r.pc() != vec || (uint32_t)r.st()->mepc->read() != pc)
    return S->fail("trap at pc %08x, reference did not trap there", pc);
  if ((uint32_t)r.st()->mcause->read() != (uint32_t)cause)
    return S->fail("cause %d, reference %u", cause, (uint32_t)r.st()->mcause->read());
  if ((uint32_t)r.st()->mtval->read() != tval)
    return S->fail("tval %08x, reference %08x", tval, (uint32_t)r.st()->mtval->read());
}

extern "C" void dut_stat(const char* name, long long v) { S->stats.emplace_back(name, v); }
extern "C" void dut_cover(const char* name, long long v) { S->cov.emplace_back(name, v); }

// ---------------------------------------------------------------- memory
struct Memory {
  std::vector<uint8_t> mem;
  int lat = 20, jitter = 0;
  std::mt19937 rng;
  bool busy = false;
  uint32_t addr = 0;
  int wait = 0, beat = 0;
  uint64_t reads = 0, writes = 0;

  int rnd(int n) { return n > 0 ? (int)(rng() % (unsigned)(n + 1)) : 0; }
  uint8_t* at(uint32_t a) { return &mem[(a - MEM_BASE) & (MEM_SIZE - 1) & ~7u]; }

  // inputs of the coming clock edge
  void drive(Vooo_tb* t) {
    t->mem_req_ready_i = !busy && !(jitter && rnd(3) == 0);
    bool v = busy && wait == 0 && !(jitter && rnd(3) == 0);
    t->mem_resp_valid_i = v;
    uint64_t d = 0;
    // wrong-path addresses can be anywhere; they wrap and return something
    if (v) memcpy(&d, at(addr + 8 * beat), 8);
    t->mem_resp_data_i = d;
  }
  // called just before the edge, with the outputs settled
  void clock(Vooo_tb* t) {
    if (busy && wait > 0) wait--;
    if (t->mem_resp_valid_i && ++beat == 4) busy = false;
    if (t->mem_req_valid_o && t->mem_req_ready_i) {
      uint32_t a = (uint32_t)t->mem_req_addr_o << 3;
      if (t->mem_req_we_o) {
        uint64_t d = t->mem_req_wdata_o;
        memcpy(at(a), &d, 8);
        writes++;
      } else {
        busy = true; addr = a; beat = 0; wait = lat + rnd(jitter);
        reads++;
      }
    }
  }
};

// ---------------------------------------------------------------- main
struct __attribute__((packed)) Pins {     // read back by gate_tb.cpp
  uint8_t ctl;                            // ready, resp valid, req valid, req we
  uint32_t addr;
  uint64_t wdata, rdata;
};

int main(int argc, char** argv) {
  std::map<std::string, std::string> a;
  bool log = false;
  for (int i = 1; i < argc; i++) {
    std::string k = argv[i];
    if (k == "--log") log = true;
    else if (k.rfind("--", 0) == 0 && i + 1 < argc) a[k.substr(2)] = argv[++i];
  }
  auto num = [&](const char* k, long d) { return a.count(k) ? strtol(a[k].c_str(), 0, 0) : d; };

  Sim sim; S = &sim; sim.log = log;
  std::vector<uint8_t> image(MEM_SIZE, 0);
  if (!sim.elf.load(a["elf"], image)) { fprintf(stderr, "cannot load %s\n", a["elf"].c_str()); return 2; }
  sim.ref.reset(new Reference(image));
  Memory mem;
  mem.mem = image;
  mem.lat = num("lat", 20);
  mem.jitter = num("jitter", 0);
  mem.rng.seed(num("seed", 1));

  VerilatedContext ctx;
  ctx.randReset(2);                 // unreset flops start random
  ctx.randSeed((int)num("seed", 1));
  ctx.assertOn(true);
  ctx.fatalOnError(false);
  Vooo_tb top(&ctx);
#if VM_TRACE_FST
  std::unique_ptr<VerilatedFstC> tfp;
  if (a.count("trace")) {
    ctx.traceEverOn(true);
    tfp.reset(new VerilatedFstC);
    top.trace(tfp.get(), 99);
    tfp->open(a["trace"].c_str());
  }
#endif
  Pins pins = {};
  uint64_t t = 0, cycle = 0, max_cycles = num("max-cycles", 20000000);
  auto tick = [&]() {
    top.clk = 0;
    mem.drive(&top);
    top.eval();
#if VM_TRACE_FST
    if (tfp) tfp->dump(t);
#endif
    t++;
    pins = {(uint8_t)(top.mem_req_ready_i | top.mem_resp_valid_i << 1 |
                      top.mem_req_valid_o << 2 | top.mem_req_we_o << 3),
            (uint32_t)top.mem_req_addr_o, top.mem_req_wdata_o, top.mem_resp_data_i};
    if (top.rst_n) mem.clock(&top);
    top.clk = 1;
    top.eval();
#if VM_TRACE_FST
    if (tfp) tfp->dump(t);
#endif
    t++;
    ctx.timeInc(2);
  };
  top.rst_n = 0;
  top.dump_i = 0;
  top.stat_clear_i = 0;
  top.stat_dump_i = 0;
  // assertions sample unreset state; let reset settle before arming them
  ctx.assertOn(false);
  for (int i = 0; i < 4; i++) tick();
  ctx.assertOn(true);
  top.rst_n = 1;

  // --record: the pins of ooo_top in every cycle since reset, for replaying the
  // program into the mapped netlist (gate_tb.cpp)
  FILE* rec = a.count("record") ? fopen(a["record"].c_str(), "wb") : nullptr;
  uint64_t roi_start = 0, roi_end = 0;

  std::string why;
  while (!sim.done && !sim.failed && why.empty()) {
    // the measured region starts and ends one cycle after its store commits
    top.stat_clear_i = sim.roi_event == 1;
    top.stat_dump_i  = sim.roi_event == 2;
    if (sim.roi_event == 1) roi_start = cycle;
    if (sim.roi_event == 2) { sim.roi_done = true; roi_end = cycle; }
    sim.roi_event = 0;
    tick();
    if (rec) fwrite(&pins, sizeof pins, 1, rec);
    cycle++;
    if (ctx.gotError() || ctx.gotFinish()) why = "assertion failed";
    else if (cycle > sim.last_commit_cycle + 3000) why = "hang: nothing committed for 3000 cycles";
    else if (cycle >= max_cycles) why = "cycle limit";
  }
  if (!why.empty() && !sim.failed) sim.fail("%s at cycle %llu", why.c_str(), (unsigned long long)cycle);
  // no measured region: report the whole run
  if (!sim.failed) { top.dump_i = 1; top.stat_clear_i = 0; top.stat_dump_i = !sim.roi_done; tick(); }
#if VM_TRACE_FST
  if (tfp) tfp->close();
#endif

  if (rec) fclose(rec);
  if (a.count("stats") && !sim.failed) {
    std::ofstream o(a["stats"]);
    o << "{\n";
    for (size_t i = 0; i < sim.stats.size(); i++)
      o << "  \"" << sim.stats[i].first << "\": " << sim.stats[i].second << ",\n";
    std::string c;
    for (char ch : sim.console) { if (ch == '\n') c += "\\n"; else if (ch == '"') c += "\\\""; else if (ch >= 32) c += ch; }
    o << "  \"roi_start\": " << roi_start << ",\n  \"roi_end\": " << roi_end << ",\n";
    o << "  \"mem_reads\": " << mem.reads << ",\n  \"mem_write_beats\": " << mem.writes
      << ",\n  \"console\": \"" << c << "\"\n}\n";
  }
  if (a.count("cov")) {
    std::ofstream o(a["cov"]);
    for (auto& c : sim.cov) o << c.first << " " << c.second << "\n";
  }
  if (!sim.console.empty() && !a.count("stats")) printf("%s", sim.console.c_str());
  bool pass = sim.done && !sim.failed && sim.exit_code == 1;
  printf("%s commits %llu traps %llu cycles %llu", pass ? "PASS" : "FAIL",
         (unsigned long long)sim.commits, (unsigned long long)sim.traps, (unsigned long long)cycle);
  if (sim.done && sim.exit_code != 1) printf(" tohost %u", sim.exit_code);
  printf("\n");
  fflush(stdout);
  _exit(pass ? 0 : 1);
}
