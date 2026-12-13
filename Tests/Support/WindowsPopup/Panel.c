// Link to the same native window bridge as WindowsWindowHandle/HitTest.c.
// Exercise the owned HWND and WndProc without initializing a graphics driver.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include "CRuneWin32.h"

typedef struct {
    int passive, close_on_hit;
    RuneWinWindow *window;
} State;

static int32_t dispatch(void *context, const RuneWinEvent *event) {
    State *state = context;
    if (state && event->kind == RUNE_WIN_OVERLAY_HIT) {
        if (state->close_on_hit) {
            rune_win_panel_close(state->window);
            state->window = NULL;
        }
        return !state->passive;
    }
    return 1;
}

static RuneWinWindow *create(void) {
    char error[256] = {0};
    RuneWinWindow *window = rune_win_create_cpu((const uint16_t *)L"Rune popup", 220, 150,
                                               1, 1, 0, error, sizeof(error));
    if (!window) fprintf(stderr, "%s\n", error);
    assert(window);
    return window;
}

static HWND panel(RuneWinWindow *root, State *state) {
    RuneWinWindow *w = state->window = create();
    assert(!rune_win_panel_setup(w, w, state->passive));
    assert(rune_win_panel_setup(w, root, state->passive));
    HWND hwnd = (HWND)rune_win_hwnd(w);
    assert(IsWindow(hwnd) && !IsWindowVisible(hwnd));
    assert(GetWindowThreadProcessId(hwnd, NULL) == GetCurrentThreadId());
    assert(GetWindow(hwnd, GW_OWNER) == (HWND)rune_win_hwnd(root));
    assert(!rune_win_panel_place(w, 40, 60, 0, 80, 0));
    assert(rune_win_panel_place(w, 40, 60, 100, 80, 0));
    rune_win_start(w, state, dispatch, 1, 0);
    assert(!IsWindowVisible(hwnd));
    DWORD style = GetWindowLongW(hwnd, GWL_STYLE);
    DWORD ex = GetWindowLongW(hwnd, GWL_EXSTYLE);
    assert((style & WS_POPUP) && !(style & WS_CHILD));
    DWORD required = WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED;
    assert((ex & required) == required);
    assert(!!(ex & WS_EX_TRANSPARENT) == state->passive);
    HWND active = GetForegroundWindow();
    assert(rune_win_panel_place(w, 64, 80, 180, 120, 1));
    assert(IsWindowVisible(hwnd));
    assert(GetForegroundWindow() != hwnd && (!active || GetForegroundWindow() == active));
    assert(SendMessageW(hwnd, WM_MOUSEACTIVATE, 0, 0) == MA_NOACTIVATE);
    assert(SendMessageW(hwnd, WM_NCHITTEST, 0, MAKELPARAM(70, 90)) ==
            (state->passive ? HTTRANSPARENT : HTCLIENT));
    RECT rect;
    assert(GetWindowRect(hwnd, &rect));
    assert(rect.left == 64 && rect.top == 80 && rect.right == 244 && rect.bottom == 200);
    return hwnd;
}

int main(void) {
    RuneWinWindow *root = create();
    int32_t x, y;
    uint32_t dpi;
    assert(!rune_win_panel_origin(root, &x, &y, &dpi));
    rune_win_start(root, NULL, dispatch, 1, 1);
    assert(rune_win_panel_origin(root, &x, &y, &dpi) && dpi >= 48 && dpi <= 768);
    RuneWinPopupWorkArea area;
    assert(rune_win_panel_work_area(x, y, &area));
    assert(area.right > area.left && area.bottom > area.top);

    State interactive = {0}, passive = {.passive = 1}, nested = {0};
    HWND first = panel(root, &interactive);
    HWND second = panel(root, &passive);
    assert(first != second);
    rune_win_panel_close(interactive.window);
    assert(!IsWindow(first) && IsWindow(second));
    HWND third = panel(root, &nested);
    // A close from inside WndProc must retire the wrapper after dispatch.
    nested.close_on_hit = 1;
    SendMessageW(third, WM_NCHITTEST, 0, MAKELPARAM(70, 90));
    assert(!nested.window && !IsWindowVisible(third));
    // Destroy the owner first. Native teardown must detach every sibling and
    // tolerate a later close on its retained wrapper.
    rune_win_destroy(root);
    assert(!IsWindow(second) && !IsWindow(third));
    assert(!rune_win_panel_place(passive.window, 0, 0, 40, 40, 1));
    rune_win_panel_close(passive.window);
    puts("Passed owned popup, focus, passive input, nested retirement and teardown.");
    return 0;
}
