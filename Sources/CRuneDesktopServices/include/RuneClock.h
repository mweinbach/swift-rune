#ifndef RUNE_CLOCK_H
#define RUNE_CLOCK_H
#if defined(__linux__) && !defined(__ANDROID__)
#include <errno.h>
#include <stdint.h>
#include <sys/inotify.h>
#include <sys/timerfd.h>
#include <time.h>
#include <unistd.h>

#if defined(CLOCK_REALTIME)
#if defined(RUNE_CLOCK_IMPLEMENTATION)
#define RUNE_CLOCK_LINKAGE
#else
#define RUNE_CLOCK_LINKAGE static inline
#endif

// An absolute timer far in the future reports ECANCELED on a wall-clock
// step. The normal expiry just rearms the watch without publishing an event.
RUNE_CLOCK_LINKAGE int rune_clock_arm_timer(int fd) {
    struct timespec now;
    if (clock_gettime(CLOCK_REALTIME, &now)) return -1;
    struct itimerspec spec = {0};
    if (__builtin_add_overflow(now.tv_sec, 365 * 24 * 60 * 60, &spec.it_value.tv_sec))
        spec.it_value.tv_sec = sizeof(time_t) == 4 ? INT32_MAX : INT64_MAX;
    return timerfd_settime(fd, TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET, &spec, NULL);
}

RUNE_CLOCK_LINKAGE int rune_clock_open_timer(void) {
    int fd = timerfd_create(CLOCK_REALTIME, TFD_NONBLOCK | TFD_CLOEXEC);
    if (fd >= 0 && rune_clock_arm_timer(fd)) {
        close(fd);
        return -1;
    }
    return fd;
}
#undef RUNE_CLOCK_LINKAGE
#else
// Strict ISO C may already have included libc headers without POSIX time
// declarations. Do not change a client's feature macros or assume a clock ID.
#ifdef __cplusplus
extern "C" {
#endif
int rune_clock_arm_timer(int fd);
int rune_clock_open_timer(void);
#ifdef __cplusplus
}
#endif
#endif

static inline int rune_clock_drain_timer(int fd) {
    uint64_t expirations;
    ssize_t n;
    do {
        n = read(fd, &expirations, sizeof(expirations));
    } while (n < 0 && errno == EINTR);
    int cancelled = n < 0 && errno == ECANCELED;
    if (cancelled || n >= 0) rune_clock_arm_timer(fd);
    return cancelled;
}

static inline int rune_clock_watch_directory(const char *path) {
    int fd = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
    if (fd >= 0 && inotify_add_watch(fd, path, IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM |
                                    IN_CREATE | IN_DELETE | IN_ATTRIB) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static inline void rune_clock_drain_directory(int fd) {
    char events[4096];
    for (;;) {
        ssize_t n = read(fd, events, sizeof(events));
        if (n == 0 || (n < 0 && errno != EINTR)) break;
    }
}
#endif
#endif
