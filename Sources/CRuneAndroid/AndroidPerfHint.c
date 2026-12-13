#if defined(__ANDROID__)
#include "RuneAndroidPerfHint.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdbool.h>
#include <unistd.h>

typedef struct {
    void *(*manager)(void);
    void *(*create)(void *, const int32_t *, size_t, int64_t);
    int (*target)(void *, int64_t);
    int (*duration)(void *, int64_t);
    void (*close)(void *);
    int (*set_threads)(void *, const int32_t *, size_t);
    int (*reset)(void *, bool, bool, const char *);
} PerfFunctions;

static PerfFunctions perf;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

static void load_perf(void) {
    perf.manager = dlsym(RTLD_DEFAULT, "APerformanceHint_getManager");
    perf.create = dlsym(RTLD_DEFAULT, "APerformanceHint_createSession");
    perf.target = dlsym(RTLD_DEFAULT, "APerformanceHint_updateTargetWorkDuration");
    perf.duration = dlsym(RTLD_DEFAULT, "APerformanceHint_reportActualWorkDuration");
    perf.close = dlsym(RTLD_DEFAULT, "APerformanceHint_closeSession");
    perf.set_threads = dlsym(RTLD_DEFAULT, "APerformanceHint_setThreads");
    perf.reset = dlsym(RTLD_DEFAULT, "APerformanceHint_notifyWorkloadReset");
}

int32_t rune_android_current_tid(void) { return gettid(); }

void *rune_android_perf_open(const int32_t *threads, size_t count, int64_t target) {
    if (!threads || !count || target <= 0) return NULL;
    pthread_once(&load_once, load_perf);
    if (!perf.manager || !perf.create || !perf.target || !perf.duration || !perf.close) return NULL;
    void *manager = perf.manager();
    return manager ? perf.create(manager, threads, count, target) : NULL;
}

int32_t rune_android_perf_threads(void *session, const int32_t *threads, size_t count) {
    return session && threads && count && perf.set_threads && perf.set_threads(session, threads, count) == 0;
}

void rune_android_perf_target(void *session, int64_t target) {
    if (session && target > 0) perf.target(session, target);
}

void rune_android_perf_duration(void *session, int64_t work) {
    if (session && work > 0) perf.duration(session, work);
}

void rune_android_perf_reset(void *session, int32_t cpu, int32_t gpu) {
    if (session && perf.reset) perf.reset(session, cpu != 0, gpu != 0, "rune-wake");
}

void rune_android_perf_close(void *session) {
    if (session) perf.close(session);
}
#endif
