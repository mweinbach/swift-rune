#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidFrameTarget.h"
#include <time.h>

// Choreographer timestamps and System.nanoTime are CLOCK_MONOTONIC. Swift
// uses a relative app clock, so only the difference crosses the boundary.
static _Thread_local int64_t frame_target;

int64_t rune_android_exchange_frame_target(int64_t nanos) {
    int64_t previous = frame_target;
    frame_target = nanos;
    return previous;
}

int64_t rune_android_frame_lag_nanos(void) {
    struct timespec now;
    if (frame_target <= 0 || clock_gettime(CLOCK_MONOTONIC, &now)) return 0;
    int64_t ns = now.tv_sec * INT64_C(1000000000) + now.tv_nsec;
    return ns - frame_target;
}
#endif
