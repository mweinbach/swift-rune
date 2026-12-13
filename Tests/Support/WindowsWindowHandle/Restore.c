/*
 * Run on Windows from the checkout root:
 * clang -std=c11 -ISources/CRuneWin32 Tests/Support/WindowsWindowHandle/Restore.c Sources/CRuneWin32/WindowShow.c -luser32 -o restore.exe
 * Tests inactive and active reveal on a private, unswitched desktop.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include "WindowShow.h"

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "line %d: %s failed (%lu)\n", __LINE__, #condition, GetLastError()); \
        return 1; \
    } \
} while (0)

static HWND make_window(const wchar_t *title) {
    return CreateWindowExW(0, L"STATIC", title, WS_OVERLAPPEDWINDOW, 32, 48, 320, 240,
                           NULL, NULL, GetModuleHandleW(NULL), NULL);
}

int main(void) {
    HDESK original = GetThreadDesktop(GetCurrentThreadId());
    wchar_t name[64];
    swprintf(name, 64, L"RuneRestore-%lu", GetCurrentProcessId());
    HDESK desktop = CreateDesktopW(name, NULL, NULL, 0, GENERIC_ALL, NULL);
    CHECK(desktop && SetThreadDesktop(desktop));
    HWND target = make_window(L"Target");
    HWND sibling = make_window(L"Sibling");
    CHECK(target && sibling);
    CHECK(!rune_restore_minimized(target, FALSE));
    CHECK(!IsWindowVisible(target));
    for (int maximized = 0; maximized <= 1; ++maximized) {
        for (int hidden = 0; hidden <= 1; ++hidden) {
            ShowWindow(target, maximized ? SW_SHOWMAXIMIZED : SW_RESTORE);
            CHECK(!!IsZoomed(target) == maximized);
            ShowWindow(target, SW_MINIMIZE);
            CHECK(IsIconic(target));
            if (hidden) ShowWindow(target, SW_HIDE);
            ShowWindow(sibling, SW_SHOW);
            SetActiveWindow(sibling);
            SetFocus(sibling);
            CHECK(GetActiveWindow() == sibling);
            CHECK(rune_restore_minimized(target, FALSE));
            CHECK(IsWindowVisible(target) && !IsIconic(target));
            CHECK(!!IsZoomed(target) == maximized);
            CHECK(GetActiveWindow() == sibling && GetFocus() == sibling);
            CHECK(!(GetWindowLongPtrW(target, GWL_EXSTYLE) & WS_EX_NOACTIVATE));
            CHECK(!rune_restore_minimized(target, FALSE));
            ShowWindow(target, SW_MINIMIZE);
            CHECK(rune_restore_minimized(target, TRUE));
            CHECK(!IsIconic(target) && !!IsZoomed(target) == maximized);
        }
    }
    CHECK(DestroyWindow(target) && DestroyWindow(sibling));
    CHECK(SetThreadDesktop(original) && CloseDesktop(desktop));
    puts("window restoration passed");
    return 0;
}
