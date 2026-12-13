#if defined(__ANDROID__)
#include "include/RuneAndroidRetention.h"
#include <android/looper.h>
#include <stdlib.h>
#include <sys/timerfd.h>
#include <unistd.h>

// The Activity's onCreate and onDestroy callbacks run on the Java main
// looper. Only that thread operates on this list or claims a generation.
typedef struct ParkWatch {
    struct ParkWatch *next;
    uint64_t token;
    int fd;
    void (*expired)(uint64_t);
} ParkWatch;
static ParkWatch *parked;

static int expire_parked(int fd, int events, void *context) {
    (void)events;
    ParkWatch **cursor = &parked;
    while (*cursor && *cursor != context) cursor = &(*cursor)->next;
    if (*cursor && (*cursor)->fd == fd) {
        ParkWatch *expired = *cursor;
        *cursor = expired->next;
        close(fd);
        expired->expired(expired->token);
        free(expired);
    }
    return 0;
}

int32_t rune_android_watch_parked(uint64_t token, void (*expired)(uint64_t)) {
    ALooper *looper = ALooper_forThread();
    if (!token || !expired || !looper) return 0;
    for (ParkWatch *c = parked; c; c = c->next) if (c->token == token) return 0;
    ParkWatch *watch = calloc(1, sizeof(*watch));
    if (!watch) return 0;
    watch->token = token;
    watch->expired = expired;
    watch->fd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC);
    struct itimerspec timeout = {.it_value = {.tv_sec = 15}};
    if (watch->fd < 0 || timerfd_settime(watch->fd, 0, &timeout, NULL) != 0 ||
        ALooper_addFd(looper, watch->fd, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT,
                      expire_parked, watch) != 1) {
        if (watch->fd >= 0) close(watch->fd);
        free(watch);
        return 0;
    }
    watch->next = parked;
    parked = watch;
    return 1;
}

void rune_android_unwatch_parked(uint64_t token) {
    ParkWatch **cursor = &parked;
    while (*cursor && (*cursor)->token != token) cursor = &(*cursor)->next;
    if (!*cursor) return;
    ParkWatch *claimed = *cursor;
    *cursor = claimed->next;
    ALooper_removeFd(ALooper_forThread(), claimed->fd);
    close(claimed->fd);
    free(claimed);
}
#endif
