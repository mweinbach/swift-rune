#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidFrameTarget.h"
#include <time.h>

// Choreographer timestamps and System.nanoTime are CLOCK_MONOTONIC. Swift
// uses a relative app clock, so only the difference crosses the boundary.
static _Thread_local int64_t frame_target;
static _Thread_local RuneAndroidFrameAdmission *current_frame;

void rune_android_begin_frame(RuneAndroidFrameAdmission *frame, void *window, int presented) {
    *frame = (RuneAndroidFrameAdmission){current_frame, window, presented != 0, 0};
    current_frame = frame;
}

void rune_android_end_frame(RuneAndroidFrameAdmission *frame) {
    current_frame = frame->outer;
}

void *rune_android_frame_window(void) {
    return current_frame ? current_frame->window : NULL;
}

int32_t rune_android_frame_can_skip(void) {
    return current_frame && current_frame->can_skip;
}

void rune_android_frame_unchanged(void) {
    if (rune_android_frame_can_skip()) current_frame->unchanged = 1;
}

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
