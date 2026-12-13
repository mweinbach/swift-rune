#include "linux_host_call.h"

static GQueue pending = G_QUEUE_INIT;
static GMutex lock;
static GCond queued;
struct Request {
    int64_t timeout_ms;
    int work_us;
    int runs;
    int result;
};

static void work(void *context) {
    struct Request *request = context;
    if (request->work_us) {
        g_usleep(request->work_us);
        g_assert_cmpint(g_atomic_int_get(&request->result), ==, 0);
    }
    ++request->runs;
}
static void *submit(void *context) {
    struct Request *request = context;
    g_mutex_lock(&lock);
    g_cond_signal(&queued);
    int result = rune_host_call_locked(&pending, &lock, work, context, request->timeout_ms);
    g_mutex_unlock(&lock);
    g_atomic_int_set(&request->result, result);
    return NULL;
}

int main(void) {
    /* A cancelled offer must never be published, including when a new
       copy has since been queued behind it. */
    struct Request stale = {.timeout_ms = 1};
    g_thread_join(g_thread_new("stale", submit, &stale));
    g_assert_cmpint(stale.result, ==, -1);
    g_assert_true(g_queue_is_empty(&pending));
    struct Request live = {.timeout_ms = 100, .work_us = 250000};
    g_mutex_lock(&lock);
    GThread *writer = g_thread_new("live", submit, &live);
    while (g_queue_is_empty(&pending)) g_cond_wait(&queued, &lock);
    g_mutex_unlock(&lock);
    rune_host_dispatch_pending(&pending, &lock);
    g_thread_join(writer);
    g_assert_cmpint(stale.runs, ==, 0);
    g_assert_cmpint(live.runs, ==, 1);
    g_assert_cmpint(live.result, ==, 1);

    /* Repeatedly race cancellation against the actual dequeue. */
    for (int i = 0; i < 128; i++) {
        struct Request race = {.timeout_ms = 1};
        GThread *thread = g_thread_new("race", submit, &race);
        g_usleep((i % 5) * 500);
        rune_host_dispatch_pending(&pending, &lock);
        g_thread_join(thread);
        g_assert_true(g_queue_is_empty(&pending));
        g_assert_true((race.result == 1 && race.runs == 1) ||
                      (race.result == -1 && race.runs == 0));
    }
    g_cond_clear(&queued);
    g_mutex_clear(&lock);
    g_print("Linux clipboard host cancellation, claimed replies and 128 dequeue races passed\n");
}
