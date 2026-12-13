#if defined(_WIN32)
#include <windows.h>
#include "CRuneWin32.h"

int rune_win_query_minimized(uintptr_t raw) {
    HWND hwnd = (HWND)raw;
    DWORD process = 0;
    if (!hwnd || !IsWindow(hwnd) || !IsWindowVisible(hwnd) || !GetWindowThreadProcessId(hwnd, &process) ||
        process != GetCurrentProcessId()) return -1;
    return IsIconic(hwnd) != 0;
}
#endif
