#ifndef RUNE_WIN_CPU_PACE_TIMER_H
#define RUNE_WIN_CPU_PACE_TIMER_H

#include <windows.h>
#include <stdint.h>

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

/* SetTimer imposes a 10 ms minimum delay. Use a one-shot high-resolution
   timer for the CPU surface's next vblank, including during modal loops.
   The wait thread only posts a ticket. HWND and ticket stay immutable from
   arming until WaitForThreadpoolWaitCallbacks returns on the window thread. */
enum { rune_cpu_pace_message = WM_APP + 0x7b9 };
typedef struct {
    HANDLE timer;
    PTP_WAIT wait;
    HWND hwnd;
    uint32_t ticket;
} RuneCpuPaceTimer;

static VOID CALLBACK rune_cpu_pace_ready(PTP_CALLBACK_INSTANCE instance, PVOID context,
                                          PTP_WAIT wait, TP_WAIT_RESULT outcome) {
    (void)instance;
    (void)wait;
    RuneCpuPaceTimer *timer = (RuneCpuPaceTimer *)context;
    if (outcome == WAIT_OBJECT_0)
        PostMessageW(timer->hwnd, rune_cpu_pace_message, timer->ticket, 0);
}

static void rune_cpu_pace_disarm(RuneCpuPaceTimer *timer) {
    if (!timer->ticket) return;
    SetThreadpoolWait(timer->wait, NULL, NULL);
    CancelWaitableTimer(timer->timer);
    WaitForThreadpoolWaitCallbacks(timer->wait, TRUE);
    timer->ticket = 0;
}

static void rune_cpu_pace_close(RuneCpuPaceTimer *timer) {
    rune_cpu_pace_disarm(timer);
    if (timer->wait) CloseThreadpoolWait(timer->wait);
    if (timer->timer) CloseHandle(timer->timer);
    timer->timer = NULL;
    timer->wait = NULL;
}

static int rune_cpu_pace_consume(RuneCpuPaceTimer *timer, WPARAM ticket) {
    if (!ticket || ticket != timer->ticket) return 0;
    rune_cpu_pace_disarm(timer);
    return 1;
}

static int rune_cpu_pace_arm(RuneCpuPaceTimer *timer, HWND hwnd, int32_t delay_us) {
    static volatile LONG serial;
    rune_cpu_pace_disarm(timer);
    if (!hwnd || delay_us <= 0) return 0;
    if (!timer->timer) {
        timer->timer = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                              TIMER_MODIFY_STATE | SYNCHRONIZE);
        if (!timer->timer) timer->timer = CreateWaitableTimerW(NULL, FALSE, NULL);
        if (!timer->timer) return 0;
        timer->wait = CreateThreadpoolWait(rune_cpu_pace_ready, timer, NULL);
        if (!timer->wait) {
            rune_cpu_pace_close(timer);
            return 0;
        }
    }
    LARGE_INTEGER due;
    due.QuadPart = -10LL * delay_us;
    if (!SetWaitableTimer(timer->timer, &due, 0, NULL, NULL, FALSE)) return 0;
    timer->hwnd = hwnd;
    do { timer->ticket = (uint32_t)InterlockedIncrement(&serial); } while (!timer->ticket);
    SetThreadpoolWait(timer->wait, timer->timer, NULL);
    return 1;
}
#endif
