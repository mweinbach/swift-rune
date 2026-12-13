#ifndef RUNE_ANDROID_FRAME_TARGET_H
#define RUNE_ANDROID_FRAME_TARGET_H
#include <stdint.h>

// Keep the timestamp scoped to a native callback, including nested host draws.
int64_t rune_android_exchange_frame_target(int64_t nanos);

#endif
