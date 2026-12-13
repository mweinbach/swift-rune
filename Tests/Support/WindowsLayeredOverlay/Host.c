// Exercise the same native host sequence as RuneWindowsOverlayHost.
#include <assert.h>
#include <stdio.h>
#include <windows.h>
#include "CRuneWin32.h"

static int32_t dispatch(void *context, const RuneWinEvent *event) {
    if (event->kind == RUNE_WIN_FRAME) ++*(int *)context;
    return -1;
}

int main(void) {
    char error[256] = {0};
    RuneWinWindow *window = rune_win_create_cpu((const uint16_t *)L"Rune layered", 1, 1, 1, 1, 0, error, 256);
    if (!window) { fprintf(stderr, "%s\n", error); return 1; }
    int frames = 0;
    HWND hwnd = rune_win_hwnd(window);
    RuneWinOptions options = {.borderless = 1};
    rune_win_configure(window, options);
    assert(rune_win_overlay_setup(window, 0));
    // The GPU diagnostic must never disable CPU per-pixel transparency.
    assert(rune_win_overlay_setup_mode(window, 0, 1));
    rune_win_start(window, &frames, dispatch, 1, 0);
    assert(!IsWindowVisible(hwnd));
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    assert(style & WS_EX_LAYERED);
    assert(style & WS_EX_NOACTIVATE);
    assert(style & WS_EX_TOOLWINDOW);
    assert(!(style & WS_EX_APPWINDOW));
    uint32_t frame[60 * 32];
    for (unsigned i = 0; i < 60 * 32; ++i) frame[i] = 0xbf0000bf;
    rune_win_overlay_place(window, 76, 88, 60, 32);
    assert(rune_win_click_through(window, 1));
    assert(rune_win_overlay_layered(window, (const uint8_t *)frame, 60, 32, 240, 76, 88, 255, NULL));
    rune_win_show(window, 1);
    assert(IsWindowVisible(hwnd));
    assert(rune_win_overlay_layered(window, NULL, 60, 32, 0, 110, 122, 85, NULL));
    RECT r;
    assert(GetWindowRect(hwnd, &r) && r.left == 110 && r.top == 122 && r.right == 170 && r.bottom == 154);
    assert(rune_win_click_through(window, 0));
    assert(rune_win_overlay_set_keys(window, 1));
    assert(!(GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & (WS_EX_NOACTIVATE | WS_EX_TRANSPARENT)));
    int32_t dirty[] = {0, 0, 1, 1};
    frame[0] = 0xff0000ff;
    assert(rune_win_overlay_layered(window, (const uint8_t *)frame, 60, 32, 240, 110, 122, 85, dirty));
    assert(InvalidateRect(hwnd, NULL, FALSE) && UpdateWindow(hwnd));
    assert(frames > 0);
    rune_win_show(window, 0);
    rune_win_overlay_discard(window);
    assert(!rune_win_overlay_layered(window, NULL, 60, 32, 0, 110, 122, 85, NULL));
    assert(rune_win_overlay_layered(window, (const uint8_t *)frame, 60, 32, 240, 110, 122, 255, NULL));
    rune_win_destroy(window);
    puts("CPU overlay host hidden launch, reveal, input, keys, fade, repaint and release passed");
    return 0;
}
