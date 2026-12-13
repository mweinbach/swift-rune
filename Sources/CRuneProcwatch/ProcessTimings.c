#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "CRuneProcwatch.h"

#if defined(__APPLE__)
#include <mach/mach_time.h>
#include <stdatomic.h>

#if TARGET_OS_OSX
#include <libproc.h>
#include <time.h>
#include <unistd.h>

static _Atomic(uint64_t) image_realtime = UINT64_MAX;
static _Atomic(uint64_t) image_monotonic = UINT64_MAX;

static uint64_t read_clock_ns(clockid_t clock) {
    struct timespec ts;
    if (clock_gettime(clock, &ts) || ts.tv_sec < 0 || ts.tv_nsec < 0 ||
        ts.tv_nsec >= 1000000000L ||
        (uint64_t)ts.tv_sec > (UINT64_MAX - (uint64_t)ts.tv_nsec) / UINT64_C(1000000000))
        return UINT64_MAX;
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

/* dyld runs this before main after each exec, even if a launcher kept
   the same PID. No allocation or Swift initialization here. Read only
   the clocks below. Never take the address of a __mod_init_func slot,
   which ld-prime can lower to __TEXT,__init_offsets on macOS 13+. */
__attribute__((constructor)) static void record_macos_image_start(void) {
    atomic_store_explicit(&image_realtime, read_clock_ns(CLOCK_REALTIME), memory_order_release);
    atomic_store_explicit(&image_monotonic, read_clock_ns(CLOCK_MONOTONIC), memory_order_release);
}

void rune_perf_macos_image_start(uint64_t *realtime, uint64_t *monotonic) {
    *realtime = atomic_load_explicit(&image_realtime, memory_order_acquire);
    *monotonic = atomic_load_explicit(&image_monotonic, memory_order_acquire);
}

bool rune_perf_macos_process_start(uint64_t *seconds, uint64_t *microseconds) {
    struct proc_bsdinfo info;
    int size = (int)sizeof(info);
    if (proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, size) != size) return false;
    *seconds = info.pbi_start_tvsec;
    *microseconds = info.pbi_start_tvusec;
    return true;
}
#endif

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
