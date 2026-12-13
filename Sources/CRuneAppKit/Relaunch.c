// crates/rune/src/quit/relaunch.rs
#include "CRuneAppKit.h"
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX
#include <errno.h>
#include <signal.h>
#include <sys/event.h>
#include <time.h>
#include <unistd.h>

static int running(pid_t pid) {
    return kill(pid, 0) == 0;
}

static int wait_exit(int queue, pid_t pid, uint64_t deadline) {
    struct kevent request, result = {0};
    EV_SET(&request, (uintptr_t)pid, EVFILT_PROC, EV_ADD | EV_ONESHOT | EV_RECEIPT,
           NOTE_EXIT, 0, NULL);
    for (;;) {
        int count = kevent(queue, &request, 1, &result, 1, NULL);
        if (count < 0 && errno == EINTR) {
            if (!running(pid) || clock_gettime_nsec_np(CLOCK_MONOTONIC) >= deadline) return 1;
            continue;
        }
        if (count <= 0) return 0;
        if (result.flags & EV_ERROR) {
            if (result.data == 0) break;
            return result.data == ESRCH;
        }
        if (result.filter == EVFILT_PROC && (result.fflags & NOTE_EXIT)) return 1;
        break;
    }
    // A parent can exit between the first liveness check and registration.
    while (running(pid)) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) return 1;
        uint64_t remaining = deadline - now;
        struct timespec wait = {
            .tv_sec = (time_t)(remaining / 1000000000),
            .tv_nsec = (long)(remaining % 1000000000)
        };
        int count = kevent(queue, NULL, 0, &result, 1, &wait);
        if (count >= 0) return 1;
        if (errno != EINTR) return 0;
    }
    return 1;
}

int32_t rune_app_wait_relaunch_parent(uint32_t pid, uint32_t timeout_ms) {
    if (!pid || pid > INT32_MAX || !timeout_ms || !running((pid_t)pid)) return 1;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + (uint64_t)timeout_ms * 1000000;
    int queue = kqueue();
    if (queue == -1) return 0;
    int result = wait_exit(queue, (pid_t)pid, deadline);
    close(queue);
    return result;
}
#endif
#endif
