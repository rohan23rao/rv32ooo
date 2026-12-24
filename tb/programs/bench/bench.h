// What the benchmarks share. The harness watches the stores to `console` and
// `roi`; everything between roi_begin() and roi_end() is what gets reported.
#ifndef BENCH_H
#define BENCH_H

#include <stddef.h>
#include <stdint.h>

extern volatile uint32_t console, roi;

static inline void roi_begin(void) { roi = 1; }
static inline void roi_end(void)   { roi = 2; }

static inline uint32_t rdcycle(void) {
  uint32_t c;
  __asm__ volatile("csrr %0, mcycle" : "=r"(c));
  return c;
}
static inline uint32_t rdmispredicts(void) {
  uint32_t c;
  __asm__ volatile("csrr %0, mhpmcounter3" : "=r"(c));
  return c;
}

int   print(const char *fmt, ...);        // %d %u %x %s %c, widths ignored
void *memcpy(void *d, const void *s, size_t n);
void *memset(void *d, int c, size_t n);
char *strcpy(char *d, const char *s);
int   strcmp(const char *a, const char *b);

#endif
