// Stands in for the util.h that Dhrystone's main includes.
#include "bench.h"
#define debug_printf      print
#define printf            print
#define setStats(on)      ((on) ? roi_begin() : roi_end())
#define read_csr(r)       rdcycle()
