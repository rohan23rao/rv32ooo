// Replays a recorded program into a mapped netlist of ooo_top, compares every
// output with the RTL in every cycle and counts how often each net switches.
//
//   gate_sim TABLE PINS FROM TO OUT
//
// TABLE comes from scripts/gate_table.py: cells in topological order with their
// truth tables. There are no delays, so there are no glitches either: a cell is
// evaluated once per cycle, after its inputs, and only if one of them changed.
// A flip-flop behind clock gates is clocked only when
// every gate on its clock path is enabled.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <random>
#include <vector>

struct __attribute__((packed)) Pins {     // written by ooo_tb.cpp
  uint8_t ctl;
  uint32_t addr;
  uint64_t wdata, rdata;
};
struct Gate { uint64_t tt; uint32_t in[6], out; };
struct Flop { uint32_t d, q, rst, dom; uint8_t inv; uint32_t set; };
struct Sram {
  uint32_t width, depth, en, we;
  std::vector<uint32_t> a, wd, wm, rd;
  std::vector<uint8_t> mem;               // one byte per bit
};

static FILE* tf;
static uint32_t num() { unsigned x; if (fscanf(tf, "%u", &x) != 1) exit(3); return x; }
static std::vector<uint32_t> list() {
  std::vector<uint32_t> v(num());
  for (auto& x : v) x = num();
  return v;
}

int main(int argc, char** argv) {
  if (argc != 6) return 2;
  tf = fopen(argv[1], "r");
  FILE* pf = fopen(argv[2], "rb");
  if (!tf || !pf) return 2;
  uint64_t from = strtoull(argv[3], 0, 10), to = strtoull(argv[4], 0, 10);

  uint32_t nets = num();
  // rst_n, ready, resp valid, resp data, req valid, req we, addr, wdata
  uint32_t rst = num(), rdy = num(), rv = num();
  auto rdata = list();
  uint32_t qv = num(), qwe = num();
  auto qa = list(), qd = list();
  std::vector<std::vector<uint32_t>> dom(num());
  for (auto& d : dom) d = list();
  std::vector<Gate> g(num());
  for (auto& x : g) {
    unsigned long long tt;
    if (fscanf(tf, "%llx", &tt) != 1) return 3;
    x.tt = tt;
    for (auto& i : x.in) i = num();
    x.out = num();
  }
  std::vector<Flop> ff(num());
  for (auto& f : ff) { f.d = num(); f.q = num(); f.rst = num(); f.dom = num(); f.inv = num(); f.set = num(); }
  std::vector<Sram> sr(num());
  std::mt19937 rng(1);
  for (auto& s : sr) {
    s.width = num(); s.depth = num(); s.en = num(); s.we = num();
    s.a = list(); s.wd = list(); s.wm = list(); s.rd = list();
    s.mem.resize(size_t(s.width) * s.depth);
    for (auto& b : s.mem) b = rng() & 1;
  }

  // cells by level, and the cells each net feeds
  std::vector<uint32_t> net_lvl(nets), lvl(g.size()), fan0(nets + 1), fan;
  uint32_t top = 0;
  for (size_t i = 0; i < g.size(); i++) {
    for (uint32_t x : g[i].in) lvl[i] = std::max(lvl[i], net_lvl[x]);
    net_lvl[g[i].out] = lvl[i] + 1;
    top = std::max(top, lvl[i] + 1);
    for (uint32_t x : g[i].in) if (x > 1) fan0[x + 1]++;
  }
  for (uint32_t i = 0; i < nets; i++) fan0[i + 1] += fan0[i];
  fan.resize(fan0[nets]);
  std::vector<uint32_t> at(fan0.begin(), fan0.end() - 1);
  for (size_t i = 0; i < g.size(); i++)
    for (uint32_t x : g[i].in) if (x > 1) fan[at[x]++] = i;

  std::vector<uint8_t> v(nets), en(dom.size(), 1), nx(ff.size()), dirty(g.size(), 1);
  std::vector<std::vector<uint32_t>> todo(top);
  for (size_t i = 0; i < g.size(); i++) todo[lvl[i]].push_back(i);
  std::vector<uint64_t> t1(nets), tc(nets), since(nets), encnt(dom.size());
  uint64_t n = 0, w = 0;                  // cycle, and cycles counted
  bool count = false;
  v[1] = 1;
  std::vector<std::pair<uint32_t, uint8_t>> rd;

  auto set = [&](uint32_t net, uint8_t x) {
    if (v[net] == x) return;
    if (count) {
      tc[net]++;
      if (!x) t1[net] += w - since[net];
      since[net] = w;
    }
    v[net] = x;
    for (uint32_t i = fan0[net]; i < fan0[net + 1]; i++) {
      uint32_t c = fan[i];
      if (!dirty[c]) { dirty[c] = 1; todo[lvl[c]].push_back(c); }
    }
  };
  for (auto& f : ff) set(f.q, rng() & 1); // no reset: unknown at power-up

  auto settle = [&] {
    for (auto& l : todo) {
      for (size_t k = 0; k < l.size(); k++) {
        const Gate& x = g[l[k]];
        dirty[l[k]] = 0;
        unsigned i = v[x.in[0]] | v[x.in[1]] << 1 | v[x.in[2]] << 2 | v[x.in[3]] << 3 |
                     v[x.in[4]] << 4 | v[x.in[5]] << 5;
        set(x.out, x.tt >> i & 1);
      }
      l.clear();
    }
  };
  auto edge = [&] {
    for (size_t d = 1; d < dom.size(); d++) {
      en[d] = 1;
      for (uint32_t e : dom[d]) en[d] &= v[e];
    }
    for (size_t i = 0; i < ff.size(); i++) {
      const Flop& f = ff[i];
      nx[i] = !v[f.rst] ? f.inv : !v[f.set] ? uint8_t(!f.inv) : en[f.dom] ? uint8_t(v[f.d] ^ f.inv) : v[f.q];
    }
    for (auto& s : sr) {
      if (!v[s.en]) continue;
      size_t a = 0;
      for (size_t i = 0; i < s.a.size(); i++) a |= size_t(v[s.a[i]]) << i;
      uint8_t* row = &s.mem[a * s.width];
      if (v[s.we]) {
        for (uint32_t b = 0; b < s.width; b++) if (v[s.wm[b / 8]]) row[b] = v[s.wd[b]];
      } else {
        for (uint32_t b = 0; b < s.width; b++) if (s.rd[b] > 1) rd.push_back({s.rd[b], row[b]});
      }
    }
    for (size_t i = 0; i < ff.size(); i++) set(ff[i].q, nx[i]);
    for (auto& x : rd) set(x.first, x.second);
    rd.clear();
  };

  set(rst, 0);
  for (int i = 0; i < 4; i++) { settle(); edge(); }
  set(rst, 1);

  Pins p;
  uint64_t bad = 0;
  while (fread(&p, sizeof p, 1, pf) == 1 && n < to) {
    set(rdy, p.ctl & 1);
    set(rv, p.ctl >> 1 & 1);
    for (size_t i = 0; i < rdata.size(); i++) set(rdata[i], p.rdata >> i & 1);
    settle();
    bool rq = p.ctl >> 2 & 1, we = p.ctl >> 3 & 1;
    uint32_t a = 0;
    uint64_t d = 0;
    for (size_t i = 0; i < qa.size(); i++) a |= uint32_t(v[qa[i]]) << i;
    for (size_t i = 0; i < qd.size(); i++) d |= uint64_t(v[qd[i]]) << i;
    if (v[qv] != rq || (rq && (v[qwe] != we || a != p.addr || (we && d != p.wdata))))
      if (!bad++) printf("cycle %llu: the netlist and the RTL differ\n", (unsigned long long)n);
    if (n == from) count = true;          // everything is settled: start here
    if (count) w++;
    edge();
    if (count) for (size_t i = 0; i < dom.size(); i++) encnt[i] += en[i];
    n++;
  }
  for (uint32_t i = 0; i < nets; i++) if (v[i]) t1[i] += w - since[i];
  FILE* of = fopen(argv[5], "w");
  fprintf(of, "%llu\n", (unsigned long long)w);
  for (uint64_t e : encnt) fprintf(of, "%llu\n", (unsigned long long)e);
  for (uint32_t i = 0; i < nets; i++)
    fprintf(of, "%llu %llu\n", (unsigned long long)t1[i], (unsigned long long)tc[i]);
  fclose(of);
  printf("%llu cycles compared, %llu differ\n", (unsigned long long)n, (unsigned long long)bad);
  return bad != 0;
}
