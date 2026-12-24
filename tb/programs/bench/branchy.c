// Branches that depend on random bits: no predictor can do better than
// guessing. The work on both sides is short.
#include "bench.h"

int main(void) {
  uint32_t s = 0xACE1u, a = 0, b = 0, c = 0;
  roi_begin();
  for (int i = 0; i < 8000; i++) {
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;       // xorshift32
    if (s & 0x100)  a += s; else a ^= s;
    if (s & 0x8000) b += a; else b -= 3;
    c += (uint32_t)i;
  }
  roi_end();
  __asm__ volatile("" : : "r"(a), "r"(b));
  return c != 8000u * 7999u / 2;
}
