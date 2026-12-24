// Predictable loops over arrays that fit in the D-cache: y = 3*x + y and a
// running sum. No branch to miss, no cache miss after the first pass.
#include "bench.h"

#define N 256
static int32_t x[N], y[N];

int main(void) {
  for (int i = 0; i < N; i++) { x[i] = i; y[i] = 2 * i; }
  int32_t sum = 0;
  roi_begin();
  for (int k = 0; k < 40; k++)
    for (int i = 0; i < N; i++) {
      int32_t t = (x[i] << 1) + x[i] + y[i];
      y[i] = t;
      sum += t;
    }
  roi_end();
  // y after pass k is (2 + 3k) i, k = 1..40
  int32_t want = 0;
  for (int k = 1; k <= 40; k++) want += (2 + 3 * k) * (N * (N - 1) / 2);
  return sum != want;
}
