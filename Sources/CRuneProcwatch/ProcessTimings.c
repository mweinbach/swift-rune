#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "CRuneProcwatch.h"

#if defined(__APPLE__)
#include <mach/mach_time.h>
#include <stdatomic.h>

uint64_t rune_procwatch_mach_timebase(void) {
    static _Atomic(uint64_t) ratio;
    uint64_t cached = atomic_load_explicit(&ratio, memory_order_relaxed);
    if (cached) return cached;
    mach_timebase_info_data_t info = {0};
    if (mach_timebase_info(&info) != KERN_SUCCESS || !info.numer || !info.denom) return 0;
    uint64_t packed = ((uint64_t)info.numer << 32) | info.denom;
    atomic_store_explicit(&ratio, packed, memory_order_relaxed);
    return packed;
}
#endif

#if (defined(__linux__) && !defined(__ANDROID__)) || defined(__FreeBSD__) || defined(__OpenBSD__)
#include <sys/resource.h>
#endif

bool rune_perf_thread_major_faults(uint64_t *faults) {
#if defined(RUSAGE_THREAD)
    struct rusage usage;
    if (!faults || getrusage(RUSAGE_THREAD, &usage) || usage.ru_majflt < 0) return false;
    *faults = (uint64_t)usage.ru_majflt;
    return true;
#else
    (void)faults;
    return false;
#endif
}

#if defined(__linux__) && !defined(__ANDROID__)
#include <time.h>

/* A child may have waited for a long time between fork and exec. A loader
   timestamp belongs to this image, unlike the inherited /proc start tick. */
static uint64_t image_start = UINT64_MAX;
__attribute__((constructor)) static void record_image_start(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_BOOTTIME, &ts) != 0 || ts.tv_sec < 0 ||
        ts.tv_nsec < 0 || ts.tv_nsec >= 1000000000L) return;
    if ((uint64_t)ts.tv_sec > (UINT64_MAX - (uint64_t)ts.tv_nsec) / UINT64_C(1000000000)) return;
    image_start = (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}
#endif

bool rune_perf_image_start_boottime(uint64_t *nanoseconds) {
#if defined(__linux__) && !defined(__ANDROID__)
    if (!nanoseconds || image_start == UINT64_MAX) return false;
    *nanoseconds = image_start;
    return true;
#else
    (void)nanoseconds;
    return false;
#endif
}
