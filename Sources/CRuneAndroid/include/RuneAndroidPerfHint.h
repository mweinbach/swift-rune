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
// Native window handles are borrowed only for each call. The host closes its
// session before releasing a window and does not retain Java surface objects.
int64_t rune_android_perf_now(void);
int32_t rune_android_perf_supports_v2(void);
void *rune_android_perf_open_surface(const int32_t *threads, size_t count, int64_t target, void *window);
void rune_android_perf_surface(void *session, void *window);
void rune_android_perf_sample(void *session, int64_t start, int64_t total, int64_t cpu, int64_t gpu);
void rune_android_perf_boost(void *session, int32_t cpu, int32_t gpu, int32_t spike);
#endif
