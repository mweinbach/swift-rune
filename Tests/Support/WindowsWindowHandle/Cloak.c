// Link with the same native window bridge as HitTest.c.
// Uses the CPU path. No GL context, foreground desktop or physical mouse input required.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include "CRuneWin32.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static unsigned presses, releases, lost;
static int32_t dispatch(void *context, const RuneWinEvent *event) {
    (void)context;
    if (event->kind == RUNE_WIN_CAPTURE_LOST) ++lost;
    if (event->kind == RUNE_WIN_DOWN || event->kind == RUNE_WIN_UP) {
        assert(event->value == 0 && event->x == 13 && event->y == 8);
        if (event->kind == RUNE_WIN_DOWN) { assert(presses == releases); ++presses; }
        else { assert(presses == releases + 1); ++releases; }
    }
    return 1;
}

int main(void) {
    char error[256] = {0};
    RuneWinWindow *window = rune_win_create_cpu((const uint16_t *)L"Rune DWM concealment", 180, 140,
                                                1, 1, 0, error, sizeof(error));
    if (!window) { fprintf(stderr, "%s\n", error); return 1; }
    HWND hwnd = (HWND)rune_win_hwnd(window);
    assert(!rune_win_is_concealed(window) && !rune_win_set_concealed(window, 1));
    rune_win_start(window, NULL, dispatch, 1, 1);
    LPARAM position = MAKELPARAM(13, 8);
    SendMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, position);
    SendMessageW(hwnd, WM_LBUTTONUP, 0, position);
    SendMessageW(hwnd, WM_LBUTTONDBLCLK, MK_LBUTTON, position);
    assert(presses == 2 && releases == 1 && !lost && GetCapture() == hwnd);

    // The user may conceal during the temporary startup cloak. Lifting
    // startup while the drag is in flight must keep both grab and hit mask.
    if (rune_win_set_concealed(window, 1)) {
        assert(rune_win_is_concealed(window) && GetCapture() == hwnd);
        RECT client;
        assert(GetClientRect(hwnd, &client));
        int width = client.right, height = client.bottom;
        assert(width > 0 && height > 0);
        uint8_t *pixels = calloc((size_t)width * height, 4);
        assert(pixels && rune_win_cpu_present(window, pixels, width, height, width * 4, NULL, 0, 1));
        free(pixels);
        assert(rune_win_is_concealed(window) && GetCapture() == hwnd);
        assert(!rune_win_drag_target_visible(window));
        assert(rune_win_click_through(window, 1));
        assert(GetCapture() == hwnd);
        SendMessageW(hwnd, WM_LBUTTONUP, 0, position);
        assert(!lost && releases == 2);
        assert(rune_win_set_concealed(window, 0));
        assert(!rune_win_is_concealed(window));
        assert(GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT);
        assert(rune_win_click_through(window, 0));
        assert(!(GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT));
        assert(rune_win_set_concealed(window, 1));
        rune_win_show(window, 0);
        assert(!rune_win_is_concealed(window) && !IsWindowVisible(hwnd));
        assert(!rune_win_set_concealed(window, 1));
    } else {
        // DWM cloaking can be unavailable on a non-composited desktop.
        SendMessageW(hwnd, WM_LBUTTONUP, 0, position);
        assert(!rune_win_is_concealed(window));
    }
    assert(!lost && presses == 2 && releases == 2);
    rune_win_destroy(window);
    puts("Passed native double-click, capture and concealment checks.");
    return 0;
}
