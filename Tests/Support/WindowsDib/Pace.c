// Standalone Win32 CPU pacing timer probe. Link with User32.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "CpuPaceTimer.h"
#include <assert.h>
#include <stdio.h>

static WPARAM next_ticket(HWND hwnd) {
    MSG msg = {0};
    ULONGLONG stop = GetTickCount64() + 5000;
    do {
        if (PeekMessageW(&msg, hwnd, rune_cpu_pace_message, rune_cpu_pace_message, PM_REMOVE))
            return msg.wParam;
        MsgWaitForMultipleObjects(0, NULL, FALSE, 10, QS_POSTMESSAGE);
    } while (GetTickCount64() < stop);
    assert(!"no vblank message");
    return 0;
}

int main(void) {
    HWND window = CreateWindowExW(0, L"STATIC", L"Rune pace", 0,
                                   0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL);
    assert(window);
    RuneCpuPaceTimer timer = {0};
    assert(!rune_cpu_pace_arm(&timer, NULL, 500));
    assert(rune_cpu_pace_arm(&timer, window, 1000));
    WPARAM first = next_ticket(window);
    assert(first);
    assert(rune_cpu_pace_arm(&timer, window, 1000));
    assert(!rune_cpu_pace_consume(&timer, first));
    WPARAM second = next_ticket(window);
    assert(second && second != first);
    assert(rune_cpu_pace_consume(&timer, second));
    assert(!rune_cpu_pace_consume(&timer, second));
    for (int i = 0; i < 100; ++i) {
        assert(rune_cpu_pace_arm(&timer, window, 1));
        uint32_t ticket = timer.ticket;
        rune_cpu_pace_disarm(&timer);
        assert(!rune_cpu_pace_consume(&timer, ticket));
    }
    assert(rune_cpu_pace_arm(&timer, window, 1));
    rune_cpu_pace_close(&timer);
    assert(!timer.wait && !timer.timer && !timer.ticket);
    rune_cpu_pace_close(&timer);
    DestroyWindow(window);
    puts("Passed CPU vblank dispatch, cancellation, stale tickets and shutdown.");
    return 0;
}
