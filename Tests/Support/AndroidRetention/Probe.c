#include "android/looper.h"
#include "RuneAndroidRetention.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/timerfd.h>

static ALooper loop;
static int fd, reject;
static Callback fire;
static void *ctx;
static uint64_t expired;

ALooper *ALooper_forThread(void) { return &loop; }

int ALooper_addFd(ALooper *owner, int value, int id, int events, Callback callback, void *state) {
    assert(owner == &loop && !loop.active);
    assert(id == ALOOPER_POLL_CALLBACK && events == ALOOPER_EVENT_INPUT);
    struct itimerspec delay;
    assert(timerfd_gettime(value, &delay) == 0);
    assert(delay.it_value.tv_sec >= 14 && delay.it_value.tv_sec <= 15);
    assert(delay.it_interval.tv_sec == 0 && delay.it_interval.tv_nsec == 0);
    fd = value;
    if (reject) return -1;
    fire = callback;
    ctx = state;
    loop.active = 1;
    return 1;
}

int ALooper_removeFd(ALooper *owner, int value) {
    assert(owner == &loop && fd == value && loop.active);
    loop.active = 0;
    return 1;
}

static void expire(uint64_t token) {
    assert(!expired && token);
    expired = token;
}

int main(void) {
    assert(!rune_android_watch_parked(0, expire));
    assert(!rune_android_watch_parked(1, NULL));
    reject = 1;
    assert(!rune_android_watch_parked(1, expire));
    assert(fcntl(fd, F_GETFD) == -1 && errno == EBADF);
    reject = 0;
    for (uint64_t token = 1; token <= 128; token++) {
        assert(rune_android_watch_parked(token, expire));
        assert(!rune_android_watch_parked(token, expire));
        rune_android_unwatch_parked(token + 1);
        assert(loop.active);
        if (token & 1) {
            rune_android_unwatch_parked(token);
            assert(!loop.active && !expired);
        } else {
            assert(fire(fd, ALOOPER_EVENT_INPUT, ctx) == 0);
            loop.active = 0;
            assert(expired == token);
            expired = 0;
        }
        rune_android_unwatch_parked(token);
        assert(fcntl(fd, F_GETFD) == -1 && errno == EBADF);
    }
    puts("Android retention watchdog passed 128 claimed and abandoned generations");
}
