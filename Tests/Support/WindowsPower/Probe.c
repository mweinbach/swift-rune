#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <assert.h>
#include <stdio.h>
#include "RuneWinPower.h"

typedef struct {
    unsigned count, released;
    uintptr_t events[6];
} Events;

static void signal(void *context, int32_t session, uintptr_t code, int32_t automatic) {
    Events *events = context;
    assert(events->count < 6 && !events->released);
    assert(!automatic || (!session && code == PBT_APMRESUMEAUTOMATIC));
    events->events[events->count++] = (session ? 256u : 0u) | code;
}

static void released(void *context) {
    Events *events = context;
    events->released++;
}

static BOOL CALLBACK find_window(HWND window, LPARAM context) {
    wchar_t name[128];
    if (GetClassNameW(window, name, 128) && !lstrcmpW(name, L"RuneSwiftPowerWatch")) {
        *(HWND *)context = window;
        return FALSE;
    }
    return TRUE;
}

int main(void) {
    uint32_t now, last_input;
    assert(!rune_win_idle_ticks(NULL, &last_input));
    assert(!rune_win_idle_ticks(&now, NULL));
    DWORD before = GetTickCount();
    assert(rune_win_idle_ticks(&now, &last_input));
    assert((uint32_t)(now - before) <= (uint32_t)(GetTickCount() - before));
    for (unsigned attempt = 0; attempt < 2; ++attempt) {
        Events events = {0};
        RuneWinPower *watch = rune_win_power_start(&events, signal, released);
        assert(watch);
        HWND hwnd = NULL;
        EnumThreadWindows(GetCurrentThreadId(), find_window, (LPARAM)&hwnd);
        assert(hwnd && !IsWindowVisible(hwnd));
        SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMPOWERSTATUSCHANGE, 0);
        assert(!events.count);
        assert(SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMSUSPEND, 0));
        assert(SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMRESUMEAUTOMATIC, 0));
        assert(SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMRESUMESUSPEND, 0));
        SendMessageW(hwnd, WM_WTSSESSION_CHANGE, 7, 0);
        SendMessageW(hwnd, WM_WTSSESSION_CHANGE, 8, 0);
        assert(events.count == 5);
        assert(events.events[0] == PBT_APMSUSPEND && events.events[1] == PBT_APMRESUMEAUTOMATIC);
        assert(events.events[2] == PBT_APMRESUMESUSPEND);
        assert(events.events[3] == 263 && events.events[4] == 264);
        if (attempt) assert(DestroyWindow(hwnd));
        rune_win_power_stop(watch);
        assert(!IsWindow(hwnd));
        assert(events.released == 1);
    }
    puts("Win32 sleep and lock watcher passed");
    return 0;
}
