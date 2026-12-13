#if defined(__ANDROID__)
#include "RuneAndroidPerfHint.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdbool.h>
#include <time.h>
#include <unistd.h>

typedef int (*NotifyFn)(void *, bool, bool, const char *);
typedef void (*SetDurationFn)(void *, int64_t);

typedef struct {
    void *(*manager)(void);
    void *(*create)(void *, const int32_t *, size_t, int64_t);
    int (*target)(void *, int64_t);
    int (*duration)(void *, int64_t);
    void (*close)(void *);
    int (*set_threads)(void *, const int32_t *, size_t);
    NotifyFn reset;
    NotifyFn increase;
    NotifyFn spike;
    int (*surfaces)(void *, void **, size_t, void **, size_t);

    // Android 15 (API 35). Report all fields or use the legacy total.
    void *(*new_duration)(void);
    void (*free_duration)(void *);
    SetDurationFn start_ns;
    SetDurationFn total_ns;
    SetDurationFn cpu_ns;
    SetDurationFn gpu_ns;
    int (*report_duration)(void *, void *);

    // Android 16 (API 36). Never pass a partial configuration to the OS.
    void *(*new_config)(void);
    void (*free_config)(void *);
    void (*config_threads)(void *, const int32_t *, size_t);
    SetDurationFn config_target;
    void (*config_graphics)(void *, bool);
    void (*config_surfaces)(void *, void **, size_t, void **, size_t);
    int (*configured)(void *, void *, void **);
} PerfFunctions;

static PerfFunctions perf;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

static bool supported(void) {
    return perf.manager && perf.create && perf.target && perf.duration && perf.close;
}

static void load_perf(void) {
    perf.manager = dlsym(RTLD_DEFAULT, "APerformanceHint_getManager");
    perf.create = dlsym(RTLD_DEFAULT, "APerformanceHint_createSession");
    perf.target = dlsym(RTLD_DEFAULT, "APerformanceHint_updateTargetWorkDuration");
    perf.duration = dlsym(RTLD_DEFAULT, "APerformanceHint_reportActualWorkDuration");
    perf.close = dlsym(RTLD_DEFAULT, "APerformanceHint_closeSession");
    if (!supported()) return;
    perf.set_threads = dlsym(RTLD_DEFAULT, "APerformanceHint_setThreads");
    perf.reset = dlsym(RTLD_DEFAULT, "APerformanceHint_notifyWorkloadReset");
    perf.increase = dlsym(RTLD_DEFAULT, "APerformanceHint_notifyWorkloadIncrease");
    perf.spike = dlsym(RTLD_DEFAULT, "APerformanceHint_notifyWorkloadSpike");
    perf.surfaces = dlsym(RTLD_DEFAULT, "APerformanceHint_setNativeSurfaces");
    perf.new_duration = dlsym(RTLD_DEFAULT, "AWorkDuration_create");
    perf.free_duration = dlsym(RTLD_DEFAULT, "AWorkDuration_release");
    perf.start_ns = dlsym(RTLD_DEFAULT, "AWorkDuration_setWorkPeriodStartTimestampNanos");
    perf.total_ns = dlsym(RTLD_DEFAULT, "AWorkDuration_setActualTotalDurationNanos");
    perf.cpu_ns = dlsym(RTLD_DEFAULT, "AWorkDuration_setActualCpuDurationNanos");
    perf.gpu_ns = dlsym(RTLD_DEFAULT, "AWorkDuration_setActualGpuDurationNanos");
    perf.report_duration = dlsym(RTLD_DEFAULT, "APerformanceHint_reportActualWorkDuration2");
    perf.new_config = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_create");
    perf.free_config = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_release");
    perf.config_threads = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_setTids");
    perf.config_target = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_setTargetWorkDurationNanos");
    perf.config_graphics = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_setGraphicsPipeline");
    perf.config_surfaces = dlsym(RTLD_DEFAULT, "ASessionCreationConfig_setNativeSurfaces");
    perf.configured = dlsym(RTLD_DEFAULT, "APerformanceHint_createSessionUsingConfig");
}

int32_t rune_android_current_tid(void) { return gettid(); }

int64_t rune_android_perf_now(void) {
    struct timespec stamp;
    if (clock_gettime(CLOCK_MONOTONIC, &stamp) != 0) return 1;
    return (int64_t)stamp.tv_sec * 1000000000LL + stamp.tv_nsec;
}

int32_t rune_android_perf_supports_v2(void) {
    pthread_once(&load_once, load_perf);
    return supported() && perf.new_duration && perf.free_duration && perf.start_ns && perf.total_ns &&
           perf.cpu_ns && perf.gpu_ns && perf.report_duration;
}

void *rune_android_perf_open_surface(const int32_t *threads, size_t count, int64_t target, void *window) {
    if (!threads || !count || target <= 0) return NULL;
    pthread_once(&load_once, load_perf);
    if (!supported()) return NULL;
    void *manager = perf.manager();
    if (!manager) return NULL;
    if (window && perf.new_config && perf.free_config && perf.config_threads && perf.config_target &&
        perf.config_graphics && perf.config_surfaces && perf.configured) {
        void *config = perf.new_config();
        if (config) {
            perf.config_threads(config, threads, count);
            perf.config_target(config, target);
            perf.config_graphics(config, true);
            perf.config_surfaces(config, &window, 1, NULL, 0);
            void *session = NULL;
            int result = perf.configured(manager, config, &session);
            perf.free_config(config);
            if (session && !result) return session;
            if (session) perf.close(session);
        }
    }
    return perf.create(manager, threads, count, target);
}

void *rune_android_perf_open(const int32_t *threads, size_t count, int64_t target) {
    return rune_android_perf_open_surface(threads, count, target, NULL);
}

void rune_android_perf_surface(void *session, void *window) {
    if (session && window && perf.surfaces) perf.surfaces(session, &window, 1, NULL, 0);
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

void rune_android_perf_sample(void *session, int64_t start, int64_t total, int64_t cpu, int64_t gpu) {
    if (!session || total <= 0) return;
    if (rune_android_perf_supports_v2()) {
        void *duration = perf.new_duration();
        if (duration) {
            perf.start_ns(duration, start > 0 ? start : 1);
            perf.total_ns(duration, total);
            perf.cpu_ns(duration, cpu);
            perf.gpu_ns(duration, gpu);
            int result = perf.report_duration(session, duration);
            perf.free_duration(duration);
            if (!result) return;
        }
    }
    perf.duration(session, total);
}

void rune_android_perf_reset(void *session, int32_t cpu, int32_t gpu) {
    if (session && perf.reset) perf.reset(session, cpu != 0, gpu != 0, "rune-wake");
}

void rune_android_perf_boost(void *session, int32_t cpu, int32_t gpu, int32_t spike) {
    if (!session) return;
    NotifyFn notify = spike && perf.spike ? perf.spike : perf.increase ? perf.increase : perf.reset;
    if (notify) notify(session, cpu != 0, gpu != 0, spike ? "frame_spike" : "gesture_wake");
}

void rune_android_perf_close(void *session) {
    if (session) perf.close(session);
}
#endif
