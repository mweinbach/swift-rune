#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "include/CRuneWin32.h"

static INIT_ONCE clock_once = INIT_ONCE_STATIC_INIT;
static INIT_ONCE arm_once = INIT_ONCE_STATIC_INIT;
static LARGE_INTEGER qpc_frequency;
static BOOL native_tsc;
// A rate in cycles / second. A single atomic publication keeps the same
// calibration across render threads and avoids a lock after calibration.
static volatile LONG64 cycles_per_second;
static _Thread_local uint32_t frame_profile_flags;

uint32_t rune_win_frame_profile_flags(void) { return frame_profile_flags; }
void rune_win_set_frame_profile_flags(uint32_t flags) { frame_profile_flags = flags; }

static BOOL CALLBACK init_thread_clock(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once; (void)parameter; (void)context;
    if (!QueryPerformanceFrequency(&qpc_frequency) || qpc_frequency.QuadPart <= 0) return TRUE;
#if defined(_M_X64) || defined(__x86_64__)
    USHORT process_machine = 0, native_machine = 0;
    native_tsc = IsWow64Process2(GetCurrentProcess(), &process_machine, &native_machine)
        && native_machine == IMAGE_FILE_MACHINE_AMD64;
#endif
    return TRUE;
}

// Calibration is sampled across calls. Never sleep or spin here. A pair
// held up by preemption for over 100 us would bias every subsequent frame.
static LONG64 sample_rate(void) {
    LONG64 cached = InterlockedCompareExchange64(&cycles_per_second, 0, 0);
    if (cached > 0) return cached;
    InitOnceExecuteOnce(&clock_once, init_thread_clock, NULL, NULL);
#if defined(_M_X64) || defined(__x86_64__)
    if (!native_tsc) return 0;
    static SRWLOCK first_lock = SRWLOCK_INIT;
    static LONGLONG first_tick;
    static ULONGLONG first_cycles;
    LARGE_INTEGER before, after;
    if (!QueryPerformanceCounter(&before)) return 0;
    ULONGLONG tsc = __rdtsc();
    if (!QueryPerformanceCounter(&after)) return 0;
    LONGLONG gap = after.QuadPart - before.QuadPart;
    if (gap < 0 || gap > qpc_frequency.QuadPart / 10000) return 0;
    LONGLONG tick = before.QuadPart + gap / 2;
    if (!TryAcquireSRWLockExclusive(&first_lock)) return 0;
    if (!first_cycles) {
        first_tick = tick;
        first_cycles = tsc;
    }
    LONGLONG elapsed = tick - first_tick;
    const ULONGLONG start = first_cycles;
    ReleaseSRWLockExclusive(&first_lock);
    if (elapsed < (qpc_frequency.QuadPart + 49) / 50 || tsc <= start) return 0;
    double rate = (double)(tsc - start) * (double)qpc_frequency.QuadPart / (double)elapsed;
    if (rate >= 5e8 && rate <= 1e10) {
        LONG64 result = (LONG64)(rate + 0.5);
        cached = InterlockedCompareExchange64(&cycles_per_second, result, 0);
        return cached ? cached : result;
    }
#endif
    return 0;
}

int32_t rune_win_thread_cpu_mark(uint64_t *cycles) {
    (void)sample_rate();
    ULONGLONG now;
    if (!cycles || !QueryThreadCycleTime(GetCurrentThread(), &now)) return 0;
    *cycles = now;
    return 1;
}

double rune_win_raw_cpu_ns(uint64_t cycles) {
    LONG64 rate = sample_rate();
    return rate > 0 ? (double)cycles * 1e9 / (double)rate : -1.0;
}

// Preserve the explicit Swift bench clock on ARM and x64 emulation, where
// the guest timestamp counter can differ from the native thread's cycles.
static BOOL CALLBACK calibrate_arm_clock(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once; (void)parameter; (void)context;
    LARGE_INTEGER frequency = qpc_frequency, start, end;
    if (frequency.QuadPart <= 0) return TRUE;
    double cycles_per_ms = 0;

    // A preemption lowers the measured rate. Look for an uninterrupted millisecond
    // within the same 60 ms calibration budget used by the upstream ARM clock.
    const LONGLONG ticks = (frequency.QuadPart + 999) / 1000;
    HANDLE thread = GetCurrentThread();
    LARGE_INTEGER began;
    if (!QueryPerformanceCounter(&began)) return TRUE;
    volatile uint32_t work = 1;
    for (int round = 0; round < 60; ++round) {
        ULONGLONG first, last;
        if (!QueryPerformanceCounter(&start) || !QueryThreadCycleTime(thread, &first)) return TRUE;
        do {
            // Sample an executing core, including on virtual machines where the pause
            // hint can yield the vCPU and lower its observed cycle rate.
            for (int i = 0; i < 64; ++i) work = work * 33u + 1u;
            if (!QueryPerformanceCounter(&end)) return TRUE;
        } while (end.QuadPart - start.QuadPart < ticks);
        if (!QueryThreadCycleTime(thread, &last) || !QueryPerformanceCounter(&end)) return TRUE;
        if (last > first) {
            double rate = (double)(last - first) * (double)frequency.QuadPart /
                (1000.0 * (double)(end.QuadPart - start.QuadPart));
            if (rate > cycles_per_ms) cycles_per_ms = rate;
        }
        if (round >= 2 && end.QuadPart - began.QuadPart >= 60 * ticks) break;
    }
    if (cycles_per_ms > 0) {
        InterlockedCompareExchange64(&cycles_per_second, (LONG64)(cycles_per_ms * 1000.0 + 0.5), 0);
    }
    return TRUE;
}

double rune_win_thread_cpu_ms(void) {
    // Only explicit benchmark reads may wait for the first sample.
    if (!sample_rate()) {
        if (native_tsc) {
            for (int n = 0; n < 50 && !sample_rate(); ++n) Sleep(1);
        } else {
            InitOnceExecuteOnce(&arm_once, calibrate_arm_clock, NULL, NULL);
        }
    }
    ULONGLONG cycles;
    if (!QueryThreadCycleTime(GetCurrentThread(), &cycles)) return -1.0;
    double ns = rune_win_raw_cpu_ns(cycles);
    return ns < 0 ? -1.0 : ns / 1e6;
}
#endif
