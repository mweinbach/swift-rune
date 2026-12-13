#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include "WindowShow.h"

// SW_SHOWMAXIMIZED can send HCBT_ACTIVATE and HCBT_SETFOCUS even with
// WS_EX_NOACTIVATE. Veto only those calls on the exact HWND for the
// duration of the show. A synchronous show can reenter another window.
typedef struct InactiveShow {
    HWND hwnd;
    struct InactiveShow *outer;
    HHOOK hook;
    BOOL added_style;
} InactiveShow;

static _Thread_local InactiveShow *showing;

static LRESULT CALLBACK block_activation(int code, WPARAM wp, LPARAM lp) {
    if (code == HCBT_ACTIVATE || code == HCBT_SETFOCUS) {
        for (InactiveShow *guard = showing; guard; guard = guard->outer) {
            if ((HWND)wp == guard->hwnd) return 1;
        }
    }
    return CallNextHookEx(NULL, code, wp, lp);
}

static void begin_inactive_show(InactiveShow *guard, HWND hwnd) {
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    *guard = (InactiveShow){.hwnd = hwnd, .outer = showing, .added_style = !(style & WS_EX_NOACTIVATE)};
    showing = guard;
    guard->hook = SetWindowsHookExW(WH_CBT, block_activation, NULL, GetCurrentThreadId());
    if (guard->added_style) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, style | WS_EX_NOACTIVATE);
}

static void end_inactive_show(InactiveShow *guard) {
    if (guard->added_style && IsWindow(guard->hwnd)) {
        LONG_PTR style = GetWindowLongPtrW(guard->hwnd, GWL_EXSTYLE);
        SetWindowLongPtrW(guard->hwnd, GWL_EXSTYLE, style & ~(LONG_PTR)WS_EX_NOACTIVATE);
    }
    if (guard->hook) UnhookWindowsHookEx(guard->hook);
    showing = guard->outer;
}

void rune_show_maximized(HWND hwnd, BOOL activate) {
    if (activate || (GetForegroundWindow() == hwnd && GetActiveWindow() == hwnd)) {
        ShowWindow(hwnd, SW_SHOWMAXIMIZED);
        return;
    }
    InactiveShow guard;
    begin_inactive_show(&guard, hwnd);
    ShowWindow(hwnd, SW_SHOWMAXIMIZED);
    end_inactive_show(&guard);
}

BOOL rune_restore_minimized(HWND hwnd, BOOL activate) {
    if (!IsIconic(hwnd)) return FALSE;
    // Inspect the pre-show placement. Ordering in a hidden HWND can clear
    // both IsIconic and the flag that says where it should be restored.
    WINDOWPLACEMENT placement = {0};
    placement.length = sizeof(placement);
    BOOL maximize = GetWindowPlacement(hwnd, &placement) &&
                    (placement.flags & WPF_RESTORETOMAXIMIZED) != 0;
    InactiveShow guard;
    if (!activate) begin_inactive_show(&guard, hwnd);
    ShowWindow(hwnd, SW_RESTORE);
    if (maximize && !IsIconic(hwnd) && !IsZoomed(hwnd)) ShowWindow(hwnd, SW_MAXIMIZE);
    if (!activate) end_inactive_show(&guard);
    return TRUE;
}

void rune_restore_placement(HWND hwnd, const WINDOWPLACEMENT *saved) {
    if (saved->showCmd == SW_HIDE || (GetForegroundWindow() == hwnd && GetActiveWindow() == hwnd)) {
        SetWindowPlacement(hwnd, saved);
        return;
    }
    InactiveShow guard;
    begin_inactive_show(&guard, hwnd);
    SetWindowPlacement(hwnd, saved);
    end_inactive_show(&guard);
}
#endif
