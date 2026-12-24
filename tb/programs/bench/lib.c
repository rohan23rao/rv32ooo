// The few library functions the benchmarks need, in plain C.
#include <stdarg.h>
#include "bench.h"

void *memcpy(void *d, const void *s, size_t n) {
  uint8_t *a = d;
  const uint8_t *b = s;
  if ((((uintptr_t)a | (uintptr_t)b) & 3) == 0)
    for (; n >= 4; n -= 4, a += 4, b += 4) *(uint32_t *)a = *(const uint32_t *)b;
  while (n--) *a++ = *b++;
  return d;
}

void *memset(void *d, int c, size_t n) {
  uint8_t *a = d;
  while (n--) *a++ = (uint8_t)c;
  return d;
}

char *strcpy(char *d, const char *s) {
  char *r = d;
  while ((*d++ = *s++)) { }
  return r;
}

int strcmp(const char *a, const char *b) {
  while (*a && *a == *b) { a++; b++; }
  return *(const unsigned char *)a - *(const unsigned char *)b;
}

static void put(char c) { *(volatile uint8_t *)&console = (uint8_t)c; }

static void put_num(uint32_t v, uint32_t base) {
  char b[12];
  int n = 0;
  do { uint32_t d = v % base; b[n++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v /= base; } while (v);
  while (n) put(b[--n]);
}

int print(const char *f, ...) {
  va_list ap;
  va_start(ap, f);
  for (; *f; f++) {
    if (*f != '%') { put(*f); continue; }
    f++;
    while (*f == 'l' || (*f >= '0' && *f <= '9')) f++;
    switch (*f) {
      case 'd': { int v = va_arg(ap, int); if (v < 0) { put('-'); v = -v; } put_num((uint32_t)v, 10); break; }
      case 'u': put_num(va_arg(ap, uint32_t), 10); break;
      case 'x': put_num(va_arg(ap, uint32_t), 16); break;
      case 'c': put((char)va_arg(ap, int)); break;
      case 's': { const char *s = va_arg(ap, const char *); while (*s) put(*s++); break; }
      default:  put(*f);
    }
  }
  va_end(ap);
  return 0;
}
