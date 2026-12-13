#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "CRuneWin32.h"

typedef HRESULT (WINAPI *MonitorDpi)(HMONITOR, int, UINT *, UINT *);

static INIT_ONCE shcore_once = INIT_ONCE_STATIC_INIT;
static MonitorDpi cached_monitor_dpi;

static BOOL CALLBACK load_shcore_api(PINIT_ONCE once, PVOID param, PVOID *context) {
    (void)once;
    (void)param;
    (void)context;
    HMODULE shcore = LoadLibraryExW(L"shcore.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (shcore) {
        cached_monitor_dpi = (MonitorDpi)GetProcAddress(shcore, "GetDpiForMonitor");
        if (!cached_monitor_dpi) FreeLibrary(shcore);
    }
    return TRUE;
}

typedef struct {
    void *context;
    RuneWinDisplayVisitor visit;
    MonitorDpi monitor_dpi;
} DisplayState;

static BOOL CALLBACK display_info(HMONITOR monitor, HDC dc, LPRECT frame, LPARAM data) {
    (void)dc;
    (void)frame;
    DisplayState *state = (DisplayState *)data;
    MONITORINFOEXW info = {0};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(monitor, (MONITORINFO *)&info)) return TRUE;
    UINT xdpi = GetDpiForSystem(), ydpi = xdpi;
    if (state->monitor_dpi) state->monitor_dpi(monitor, 0, &xdpi, &ydpi);
    char name[CCHDEVICENAME * 4 + 1] = {0};
    WideCharToMultiByte(CP_UTF8, 0, info.szDevice, -1, name, sizeof name, NULL, NULL);
    const RECT r = info.rcMonitor;
    state->visit(state->context, (uint64_t)(uintptr_t)monitor, name, r.left, r.top,
                 r.right > r.left ? (uint32_t)((int64_t)r.right - r.left) : 0,
                 r.bottom > r.top ? (uint32_t)((int64_t)r.bottom - r.top) : 0,
                 xdpi ? (double)xdpi / 96.0 : 1.0, (info.dwFlags & MONITORINFOF_PRIMARY) != 0);
    return TRUE;
}

int rune_win_monitor_work_area(uint64_t monitor, RuneWinPopupWorkArea *area) {
    if (!monitor || !area || (uint64_t)(uintptr_t)monitor != monitor) return 0;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    MONITORINFO info = {.cbSize = sizeof(info)};
    BOOL ok = GetMonitorInfoW((HMONITOR)(uintptr_t)monitor, &info);
    if (previous) SetThreadDpiAwarenessContext(previous);
    if (!ok) return 0;
    *area = (RuneWinPopupWorkArea){info.rcWork.left, info.rcWork.top, info.rcWork.right, info.rcWork.bottom};
    return 1;
}

int rune_win_displays(void *context, RuneWinDisplayVisitor visit) {
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    InitOnceExecuteOnce(&shcore_once, load_shcore_api, NULL, NULL);
    DisplayState state = {context, visit, cached_monitor_dpi};
    BOOL ok = EnumDisplayMonitors(NULL, NULL, display_info, (LPARAM)&state);
    if (previous) SetThreadDpiAwarenessContext(previous);
    return ok;
}
#endif
