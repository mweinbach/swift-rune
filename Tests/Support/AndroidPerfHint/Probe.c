#include "CRuneAndroid.h"
#include "AndroidFrameTarget.h"
#include <assert.h>
#include <stdbool.h>
#include <string.h>

static int window;
#if API >= 33
static int manager, legacy, closed, default_calls;
static int64_t last_total;

void *APerformanceHint_getManager(void) { return &manager; }
void *APerformanceHint_createSession(void *m, const int32_t *tids, size_t count, int64_t target) {
    assert(m == &manager && count == 2 && tids[0] == 5 && tids[1] == 9 && target == 42);
    ++default_calls;
    return &legacy;
}
int APerformanceHint_updateTargetWorkDuration(void *s, int64_t t) {
    assert(s && t > 0);
    return 0;
}
int APerformanceHint_reportActualWorkDuration(void *s, int64_t t) {
    assert(s);
    last_total = t;
    return 0;
}
void APerformanceHint_closeSession(void *s) {
    assert(s);
    ++closed;
}
#endif

#if API >= 35
static int64_t parts[4];
static bool fail_report;
static int submitted, freed;
void *AWorkDuration_create(void) { return parts; }
void AWorkDuration_release(void *d) {
    assert(d == parts);
    ++freed;
}
void AWorkDuration_setWorkPeriodStartTimestampNanos(void *d, int64_t n) { ((int64_t *)d)[0] = n; }
void AWorkDuration_setActualTotalDurationNanos(void *d, int64_t n) { ((int64_t *)d)[1] = n; }
void AWorkDuration_setActualCpuDurationNanos(void *d, int64_t n) { ((int64_t *)d)[2] = n; }
#ifndef PARTIAL
void AWorkDuration_setActualGpuDurationNanos(void *d, int64_t n) { ((int64_t *)d)[3] = n; }
#endif
int APerformanceHint_reportActualWorkDuration2(void *s, void *d) {
    assert(s && d == parts);
    ++submitted;
    return fail_report ? 1 : 0;
}
#endif

#if API >= 36
static int notified, configured, retired, config, graphics, surfaces;
static bool reject;
int APerformanceHint_notifyWorkloadReset(void *s, bool cpu, bool gpu, const char *why) {
    assert(s && cpu && gpu && why);
    notified = 1;
    return 0;
}
#ifndef PARTIAL
int APerformanceHint_notifyWorkloadIncrease(void *s, bool cpu, bool gpu, const char *why) {
    assert(s && cpu && gpu && why);
    notified = 2;
    return 0;
}
#ifndef INCREASE_ONLY
int APerformanceHint_notifyWorkloadSpike(void *s, bool cpu, bool gpu, const char *why) {
    assert(s && cpu && gpu && strcmp(why, "frame_spike") == 0);
    notified = 3;
    return 0;
}
#endif
#endif
void *ASessionCreationConfig_create(void) { config = 0; return &config; }
void ASessionCreationConfig_release(void *c) {
    assert(c == &config);
    ++retired;
}
void ASessionCreationConfig_setTids(void *c, const int32_t *tids, size_t n) {
    assert(c == &config && n == 2 && tids[0] == 5 && tids[1] == 9);
    config |= 1;
}
void ASessionCreationConfig_setTargetWorkDurationNanos(void *c, int64_t n) {
    assert(c == &config && n == 42);
    config |= 2;
}
void ASessionCreationConfig_setGraphicsPipeline(void *c, bool enabled) {
    assert(c == &config && enabled);
    config |= 4;
}
#ifndef PARTIAL
void ASessionCreationConfig_setNativeSurfaces(void *c, void **windows, size_t n, void **controls, size_t k) {
    assert(c == &config && n == 1 && windows[0] == &window && !controls && !k);
    config |= 8;
}
#endif
int APerformanceHint_createSessionUsingConfig(void *m, void *c, void **out) {
    assert(m == &manager && c == &config && config == 15);
    ++configured;
    *out = &graphics;
    return reject ? 1 : 0;
}
int APerformanceHint_setNativeSurfaces(void *s, void **windows, size_t n, void **controls, size_t k) {
    assert(s && n == 1 && windows[0] == &window && !controls && !k);
    ++surfaces;
    return 0;
}
#endif

static void nested_admission(void) {
    assert(!rune_android_frame_window() && !rune_android_frame_can_skip());
    RuneAndroidFrameAdmission first, second;
    rune_android_begin_frame(&first, &window, 1);
    assert(rune_android_frame_window() == &window && rune_android_frame_can_skip());
    rune_android_begin_frame(&second, &second, 0);
    assert(rune_android_frame_window() == &second && !rune_android_frame_can_skip());
    rune_android_frame_unchanged();
    rune_android_end_frame(&second);
    assert(!second.unchanged && !first.unchanged);
    assert(rune_android_frame_window() == &window && rune_android_frame_can_skip());
    rune_android_frame_unchanged();
    rune_android_end_frame(&first);
    assert(first.unchanged && !rune_android_frame_window() && !rune_android_frame_can_skip());
}

int main(void) {
    nested_admission();
    int32_t tids[] = {5, 9};
    assert(rune_android_current_tid() > 0 && rune_android_perf_now() > 0);
    assert(!rune_android_perf_open(NULL, 2, 42));
    void *s = rune_android_perf_open_surface(tids, 2, 42, &window);
#if API < 33
    assert(!s && !rune_android_perf_supports_v2());
    rune_android_perf_sample(s, 1, 9, 6, 3);
    rune_android_perf_boost(s, 1, 1, 1);
#else
#if API >= 36 && !defined(PARTIAL)
    assert(s == &graphics && !default_calls && configured == 1 && retired == 1);
    rune_android_perf_close(s);
    reject = true;
    s = rune_android_perf_open_surface(tids, 2, 42, &window);
    assert(s == &legacy && configured == 2 && retired == 2 && closed == 2);
#else
    assert(s == &legacy && default_calls == 1);
#endif
    rune_android_perf_target(s, 77);
    assert(!rune_android_perf_threads(s, tids, 2));
    rune_android_perf_sample(s, 101, 9, 6, 3);
#if API >= 35 && !defined(PARTIAL)
    assert(rune_android_perf_supports_v2());
    assert(!last_total && submitted == 1 && freed == 1);
    assert(parts[0] == 101 && parts[1] == 9 && parts[2] == 6 && parts[3] == 3);
    fail_report = true;
    rune_android_perf_sample(s, 0, 81, 81, 0);
    assert(last_total == 81 && parts[0] == 1 && submitted == 2 && freed == 2);
#else
    assert(!rune_android_perf_supports_v2() && last_total == 9);
#endif
#if API >= 36
    rune_android_perf_surface(s, &window);
    assert(surfaces == 1);
    rune_android_perf_boost(s, 1, 1, 0);
#ifdef PARTIAL
    assert(notified == 1 && !configured && !retired && !submitted && !freed);
#else
    assert(notified == 2);
#endif
    notified = 0;
    rune_android_perf_boost(s, 1, 1, 1);
#ifdef PARTIAL
    assert(notified == 1);
#elif defined(INCREASE_ONLY)
    assert(notified == 2);
#else
    assert(notified == 3);
#endif
#endif
    rune_android_perf_close(s);
    int before = default_calls;
    s = rune_android_perf_open(tids, 2, 42);
    assert(s == &legacy && default_calls == before + 1);
#endif
    rune_android_perf_close(s);
    return 0;
}
