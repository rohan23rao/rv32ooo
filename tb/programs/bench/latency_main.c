// Prints one `name value` line per latency, in hundredths of a cycle.
#include "bench.h"

int lat_empty(void), lat_alu(void), lat_alu_ind(void), lat_mul(void), lat_div(void);
int lat_load(void), lat_fwd(void);

// The same instructions with the branch following a random bit and with it
// following a constant. The extra cycles over the extra mispredicts are the
// penalty.
static uint32_t branch_run(uint32_t mask, uint32_t *miss) {
  uint32_t s = 0xACE1u, a = 0;
  uint32_t m0 = rdmispredicts(), t0 = rdcycle();
  for (int i = 0; i < 2000; i++) {
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;
    if (s & mask) __asm__ volatile("addi %0, %0, 1" : "+r"(a));
    __asm__ volatile("addi %0, %0, 2" : "+r"(a));
  }
  uint32_t t1 = rdcycle();
  *miss = rdmispredicts() - m0;
  return t1 - t0;
}

int main(void) {
  int e = lat_empty();
  print("alu_to_alu %d\n",         100 * (lat_alu() - e) / 64);
  print("alu_independent %d\n",    100 * (lat_alu_ind() - e) / 64);
  print("multiply %d\n",           100 * (lat_mul() - e) / 64);
  print("divide %d\n",             100 * (lat_div() - e) / 8);
  print("load_to_use %d\n",        100 * (lat_load() - e) / 64);
  print("store_to_load_to_store %d\n", 100 * (lat_fwd() - e) / 32);
  uint32_t m0, m1;
  branch_run(0, &m0);
  uint32_t c0 = branch_run(0, &m0);
  uint32_t c1 = branch_run(0x100, &m1);
  // half of the random branches skip an instruction, 0 or 0.5 cycles
  print("mispredict_penalty %d\n", (int)(100 * (c1 - c0) / (m1 - m0)));
  return 0;
}
