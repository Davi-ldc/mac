// Launch tracing (enabled via SP_TRACE=1) and physical footprint measurement backed by mc_mem.
#import "app/trace.h"
#import "mc_mem.h"

#import <mach/mach_time.h>
#import <stdio.h>
#import <stdlib.h>

static BOOL gTraceEnabled = NO;
static double gStartMs = 0.0;

double SPMonotonicNowMs(void) {
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * (double)tb.numer / (double)tb.denom / 1e6;
}

double SPProcessFootprintMB(void) {
    return MCPhysicalFootprintMB();
}

void SPTraceInit(void) {
    gStartMs = SPMonotonicNowMs();
    const char *env = getenv("SP_TRACE");
    gTraceEnabled = (env && env[0] == '1');
}

void SPTraceLaunch(const char *stage) {
    if (!gTraceEnabled) return;
    double elapsed = SPMonotonicNowMs() - gStartMs;
    fprintf(stderr, "[SP_TRACE] %-16s +%6.1f ms (phys %.1f MB)\n", stage, elapsed, SPProcessFootprintMB());
    fflush(stderr);
}
