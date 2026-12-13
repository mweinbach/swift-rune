#ifndef RUNE_LINUX_TASKBAR_H
#define RUNE_LINUX_TASKBAR_H
#if defined(__linux__) && !defined(__ANDROID__)
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneLinuxTaskbar RuneLinuxTaskbar;
enum {
    RUNE_LAUNCHER_LOCAL, RUNE_LAUNCHER_MULTIPROCESS, RUNE_LAUNCHER_OWNER,
    RUNE_LAUNCHER_REPORT, RUNE_LAUNCHER_CLEAR, RUNE_LAUNCHER_VANISHED,
};
typedef void (*RuneLinuxLauncherEvent)(RuneLinuxTaskbar *bus, void *context, int event,
                                       const char *desktop, const char *sender, const char *mine,
                                       int64_t count, uint8_t progress, int urgent);

// Producers can post from any thread. The worker copies all arguments and delivers events serially.
RuneLinuxTaskbar *rune_linux_launcher_start(void *context, RuneLinuxLauncherEvent event);
void rune_linux_launcher_post(RuneLinuxTaskbar *, const char *desktop, int64_t count, uint8_t progress, int urgent);
void rune_linux_launcher_multiprocess(RuneLinuxTaskbar *, int enabled);
void rune_linux_launcher_close(RuneLinuxTaskbar *);

// Only call these functions from inside an event callback.
int rune_linux_launcher_acquire(RuneLinuxTaskbar *, const char *desktop, const char *name, const char *path);
void rune_linux_launcher_release(RuneLinuxTaskbar *, const char *name);
void rune_linux_launcher_send(RuneLinuxTaskbar *, const char *name, const char *path, int clear,
                              int64_t count, uint8_t progress, int urgent);
void rune_linux_launcher_emit(RuneLinuxTaskbar *, const char *uri, const char *path, int64_t count,
                              double progress, int visible, int urgent);
#ifdef __cplusplus
}
#endif
#endif
#endif
