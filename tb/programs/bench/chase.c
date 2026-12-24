// Pointer chasing: a linked list in random order, 8 KB, twice the D-cache.
// Every load needs the one before it. Next to it, some independent work that
// an out-of-order core can do while a miss is outstanding.
#include "bench.h"

#define N 512
struct node { struct node *next; uint32_t val; uint32_t pad[2]; };
static struct node nodes[N];
static uint16_t order[N];

int main(void) {
  uint32_t r = 12345;
  for (int i = 0; i < N; i++) order[i] = (uint16_t)i;
  for (int i = N - 1; i > 0; i--) {
    r = r * 1103515245u + 12345u;
    int j = (int)((r >> 16) % (uint32_t)(i + 1));
    uint16_t t = order[i]; order[i] = order[j]; order[j] = t;
  }
  for (int i = 0; i < N; i++) {
    nodes[order[i]].next = &nodes[order[(i + 1) % N]];
    nodes[order[i]].val  = (uint32_t)i;
  }

  struct node *p = &nodes[order[0]];
  uint32_t sum = 0, mix = 1;
  roi_begin();
  for (int i = 0; i < 4 * N; i++) {
    sum += p->val;
    p = p->next;
    mix = (mix << 3) ^ (mix >> 5) ^ (uint32_t)i;
    mix += mix >> 7;
  }
  roi_end();
  __asm__ volatile("" : : "r"(mix));
  return sum != 4u * (N * (N - 1) / 2);
}
