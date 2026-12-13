#ifndef RUNE_ANDROID_PERF_HINT_H
#define RUNE_ANDROID_PERF_HINT_H
#include <stdint.h>
#include <stddef.h>

// Optional Android Dynamic Performance Framework functions are resolved
// lazily, preserving the minimum Android 7 / API 24 application contract.
int32_t rune_android_current_tid(void);
void *rune_android_perf_open(const int32_t *threads, size_t count, int64_t target);
int32_t rune_android_perf_threads(void *session, const int32_t *threads, size_t count);
void rune_android_perf_target(void *session, int64_t target);
void rune_android_perf_duration(void *session, int64_t work);
void rune_android_perf_reset(void *session, int32_t cpu, int32_t gpu);
void rune_android_perf_close(void *session);
#endif
