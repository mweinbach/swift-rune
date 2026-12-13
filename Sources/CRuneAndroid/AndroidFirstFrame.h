#ifndef RUNE_ANDROID_FIRST_FRAME_H
#define RUNE_ANDROID_FIRST_FRAME_H

#include <stdint.h>

// AndroidMachine's first-frame policy for the native GLES paths. Unlike a
// renderer error (which is final), a missing native buffer may be transient.
// Count actual failed attempts, not Choreographer callbacks while paused.
typedef struct {
    uint8_t misses;
    uint8_t presented;
} RuneAndroidFirstFrame;

static inline double rune_android_first_retry(RuneAndroidFirstFrame *state) {
    static const double delay[] = {0.05, 0.1, 0.2, 0.4, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5};
    if (state->presented || state->misses >= sizeof(delay) / sizeof(delay[0])) return -1.0;
    return delay[state->misses++];
}

static inline void rune_android_first_success(RuneAndroidFirstFrame *state) {
    state->misses = 0;
    state->presented = 1;
}

#endif
