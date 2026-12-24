#include "coremark.h"

// The performance run: seeds 0, 0, 0x66, 2000 bytes.
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
ee_u32 default_num_contexts = 1;

static uint32_t t0, t1;
void start_time(void) { roi_begin(); t0 = rdcycle(); }
void stop_time(void)  { t1 = rdcycle(); roi_end(); }
CORE_TICKS get_time(void) { return t1 - t0; }
secs_ret time_in_secs(CORE_TICKS t) { return t; }       // not used for a score

void portable_init(core_portable *p, int *argc, char *argv[]) {
  (void)argc; (void)argv;
  p->portable_id = 1;
}
void portable_fini(core_portable *p) { p->portable_id = 0; }
