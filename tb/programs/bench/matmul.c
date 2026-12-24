// Dense integer matrix multiply, 16 x 16: one multiply and two loads per
// inner iteration. All three matrices fit in the D-cache.
#include "bench.h"

#define N 16
static int32_t a[N][N], b[N][N], c[N][N];

int main(void) {
  for (int i = 0; i < N; i++)
    for (int j = 0; j < N; j++) { a[i][j] = i + j; b[i][j] = (i == j) ? 3 : 0; }
  roi_begin();
  for (int rep = 0; rep < 6; rep++)
    for (int i = 0; i < N; i++)
      for (int j = 0; j < N; j++) {
        int32_t s = 0;
        for (int k = 0; k < N; k++) s += a[i][k] * b[k][j];
        c[i][j] = s;
      }
  roi_end();
  for (int i = 0; i < N; i++)
    for (int j = 0; j < N; j++) if (c[i][j] != 3 * (i + j)) return 1;
  return 0;
}
