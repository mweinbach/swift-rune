#ifndef RUNE_ANDROID_FRAME_TARGET_H
#define RUNE_ANDROID_FRAME_TARGET_H
#include <stdint.h>

// Keep the timestamp scoped to a native callback, including nested host draws.
int64_t rune_android_exchange_frame_target(int64_t nanos);

// Frame state is scoped to one callback. Keeping it out of the callbacks
// struct preserves compatibility with embedders built against older headers.
typedef struct RuneAndroidFrameAdmission {
    struct RuneAndroidFrameAdmission *outer;
    void *window;
    int can_skip;
    int unchanged;
} RuneAndroidFrameAdmission;

void rune_android_begin_frame(RuneAndroidFrameAdmission *frame, void *window, int presented);
void rune_android_end_frame(RuneAndroidFrameAdmission *frame);
#endif
