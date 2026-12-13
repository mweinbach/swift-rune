// Compile this standalone probe with User32. Deliver only to the private HWND.
#include "../../../Sources/CRuneWin32/WindowClock.c"
#include <assert.h>
#include <stdio.h>

static ZoneFingerprint zone;
static ZoneFingerprint sample(void) { return zone; }
static void emit(void *context, int32_t kind) {
    int32_t *value = context;
    *value = *value * 10 + kind;
}

int main(void) {
    int32_t kinds = 0;
    RuneWinClock *watch = rune_win_clock_create(&kinds, emit);
    assert(watch && watch->hwnd && !IsWindowVisible(watch->hwnd));
    HWND hwnd = watch->hwnd;
    watch->read_zone = sample;
    watch->last = zone;
    SendMessageW(hwnd, WM_SETTINGCHANGE, 0, (LPARAM)L"Environment");
    SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMSUSPEND, 0);
    assert(kinds == 0);
    SendMessageW(hwnd, WM_TIMECHANGE, 0, 0);
    assert(kinds == RuneClockAdjusted);
    zone.july += 3600;
    SendMessageW(hwnd, WM_TIMECHANGE, 0, 0);
    assert(kinds == 31);
    SendMessageW(hwnd, WM_SETTINGCHANGE, 0, (LPARAM)L"TimeZONE");
    SendMessageW(hwnd, WM_SETTINGCHANGE, 0, (LPARAM)L"INTL");
    assert(kinds == 3111);
    zone.january -= 86400;
    SendMessageW(hwnd, WM_SETTINGCHANGE, 0, 0);
    SendMessageW(hwnd, WM_SETTINGCHANGE, 0, 0);
    SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMRESUMEAUTOMATIC, 0);
    assert(kinds == 311112);
    rune_win_clock_destroy(watch);
    assert(!IsWindow(hwnd));
    watch = rune_win_clock_create(&kinds, emit);
    assert(watch);
    rune_win_clock_destroy(watch);
    puts("Passed hidden clock HWND, zone fingerprint, settings, automatic resume and teardown.");
    return 0;
}
