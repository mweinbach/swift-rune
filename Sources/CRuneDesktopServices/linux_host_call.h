#ifndef RUNE_LINUX_HOST_CALL_H
#define RUNE_LINUX_HOST_CALL_H
#include <glib.h>
#include <stdint.h>

/* The caller lends both the context and its stack frame to the UI thread.
   Removal and claiming both happen under the same lock. A timeout therefore
   cannot invalidate a call that is already running, or leave an unclaimed
   write in the queue after the caller reported failure. */
struct RuneHostCall {
    GCond cond;
    int done;
    void (*work)(void *);
    void *argument;
};

static inline int rune_host_call_locked(GQueue *pending, GMutex *lock,
                                       void (*work)(void *), void *argument, int64_t timeout_ms) {
    struct RuneHostCall call = {.work = work, .argument = argument};
    g_cond_init(&call.cond);
    g_queue_push_tail(pending, &call);
    if (timeout_ms >= 0) {
        gint64 until = g_get_monotonic_time() + timeout_ms * G_TIME_SPAN_MILLISECOND;
        while (!call.done && g_cond_wait_until(&call.cond, lock, until)) {}
        if (!call.done && g_queue_remove(pending, &call)) {
            g_cond_clear(&call.cond);
            return -1;
        }
    }
    /* Claimed before the deadline. Wait for the authoritative result. */
    while (!call.done) g_cond_wait(&call.cond, lock);
    g_cond_clear(&call.cond);
    return 1;
}

static inline void rune_host_dispatch_pending(GQueue *pending, GMutex *lock) {
    g_mutex_lock(lock);
    struct RuneHostCall *call;
    while ((call = g_queue_pop_head(pending))) {
        g_mutex_unlock(lock);
        call->work(call->argument);
        g_mutex_lock(lock);
        call->done = 1;
        g_cond_signal(&call->cond);
    }
    g_mutex_unlock(lock);
}
#endif
