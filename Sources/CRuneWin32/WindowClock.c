#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <stdint.h>
#include <stdlib.h>
#include "CRuneWin32.h"

typedef struct { int64_t january, july; } ZoneFingerprint;
struct RuneWinClock {
    HWND hwnd;
    void *context;
    RuneWinClockChange change;
    ZoneFingerprint last;
    ZoneFingerprint (*read_zone)(void);
};

static int64_t zone_offset(const TIME_ZONE_INFORMATION *zone, WORD month) {
    // Compare the same winter and summer instants, also in the southern hemisphere.
    SYSTEMTIME utc = {.wYear = 2026, .wMonth = month, .wDay = 15}, local;
    FILETIME global, wall;
    if (!SystemTimeToTzSpecificLocalTime(zone, &utc, &local) ||
        !SystemTimeToFileTime(&utc, &global) || !SystemTimeToFileTime(&local, &wall))
        return 0;
    ULARGE_INTEGER a = {.LowPart = global.dwLowDateTime, .HighPart = global.dwHighDateTime};
    ULARGE_INTEGER b = {.LowPart = wall.dwLowDateTime, .HighPart = wall.dwHighDateTime};
    return ((int64_t)b.QuadPart - (int64_t)a.QuadPart) / 10000000;
}

static ZoneFingerprint system_zone(void) {
    TIME_ZONE_INFORMATION zone = {0};
    if (!GetTimeZoneInformationForYear(2026, NULL, &zone) &&
        GetTimeZoneInformation(&zone) == TIME_ZONE_ID_INVALID)
        return (ZoneFingerprint){0};
    return (ZoneFingerprint){zone_offset(&zone, 1), zone_offset(&zone, 7)};
}

static LRESULT CALLBACK clock_proc(HWND hwnd, UINT message, WPARAM wp, LPARAM lp) {
    RuneWinClock *clock = (RuneWinClock *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (clock) {
        int kind = 0;
        if (message == WM_TIMECHANGE || message == WM_SETTINGCHANGE) {
            ZoneFingerprint next = clock->read_zone();
            int changed = next.january != clock->last.january || next.july != clock->last.july;
            clock->last = next;
            const wchar_t *area = message == WM_SETTINGCHANGE ? (const wchar_t *)lp : NULL;
            if (changed || (area && (!_wcsicmp(area, L"TimeZone") || !_wcsicmp(area, L"intl"))))
                kind = RuneClockZone;
            else if (message == WM_TIMECHANGE)
                kind = RuneClockAdjusted;
        } else if (message == WM_POWERBROADCAST && wp == PBT_APMRESUMEAUTOMATIC) {
            kind = RuneClockSignificant;
        }
        // A callback can destroy this watcher. Do not read it again after the call.
        if (kind) clock->change(clock->context, kind);
        if (message == WM_POWERBROADCAST) return TRUE;
        if (kind) return 0;
    }
    return DefWindowProcW(hwnd, message, wp, lp);
}

RuneWinClock *rune_win_clock_create(void *context, RuneWinClockChange change) {
    if (!change) return NULL;
    WNDCLASSW cls = {0};
    cls.hInstance = GetModuleHandleW(NULL);
    cls.lpszClassName = L"RuneSwiftClockWatch";
    cls.lpfnWndProc = clock_proc;
    if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
    RuneWinClock *clock = (RuneWinClock *)calloc(1, sizeof(*clock));
    if (!clock) return NULL;
    clock->hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, cls.lpszClassName, NULL, 0, 0,
                                  0, 0, 0, NULL, NULL, cls.hInstance, NULL);
    if (!clock->hwnd) { free(clock); return NULL; }
    clock->context = context;
    clock->change = change;
    clock->read_zone = system_zone;
    clock->last = system_zone();
    SetLastError(ERROR_SUCCESS);
    if (!SetWindowLongPtrW(clock->hwnd, GWLP_USERDATA, (LONG_PTR)clock) && GetLastError()) {
        DestroyWindow(clock->hwnd);
        free(clock);
        return NULL;
    }
    return clock;
}

void rune_win_clock_destroy(RuneWinClock *clock) {
    if (!clock) return;
    SetWindowLongPtrW(clock->hwnd, GWLP_USERDATA, 0);
    DestroyWindow(clock->hwnd);
    free(clock);
}
#endif
