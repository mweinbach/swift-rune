// Foundation's Thread.start has no failure result. Report worker startup to
// Swift before accepting any work that relies on a later callback.
#include "RuneDesktopText.h"

#if defined(RUNE_FONT_NATIVE_WORKER)
#include <stdlib.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <process.h>
#else
#include <pthread.h>
#endif

typedef struct {
    void (*run)(void *);
    void *context;
} RuneFontTask;

#if defined(_WIN32)
static unsigned __stdcall font_thread(void *opaque) {
#else
static void *font_thread(void *opaque) {
#endif
    const RuneFontTask task = *(const RuneFontTask *)opaque;
    free(opaque);
    task.run(task.context);
    return 0;
}

int32_t rune_font_start_worker(void (*run)(void *), void *context) {
    if (!run) return 0;
    RuneFontTask *task = malloc(sizeof(*task));
    if (!task) return 0;
    task->run = run;
    task->context = context;
#if defined(_WIN32)
    const uintptr_t handle = _beginthreadex(NULL, 2 * 1024 * 1024, font_thread, task, 0, NULL);
    if (handle) {
        CloseHandle((HANDLE)handle);
        return 1;
    }
#else
    pthread_attr_t attributes;
    if (pthread_attr_init(&attributes) == 0) {
        size_t size = 0;
        if (pthread_attr_getstacksize(&attributes, &size) == 0 && size < 2 * 1024 * 1024)
            (void)pthread_attr_setstacksize(&attributes, 2 * 1024 * 1024);
        pthread_t thread;
        const int started = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED) == 0
            && pthread_create(&thread, &attributes, font_thread, task) == 0;
        pthread_attr_destroy(&attributes);
        if (started) return 1;
    }
#endif
    free(task);
    return 0;
}
#endif
