// Link this probe with the same native bridge as WindowsWindowHandle/Cloak.c.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "CRuneWin32.h"
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>

typedef struct {
    RuneWinWindow *window;
    uint32_t *pixels;
    int width, height, submitting, frames, nested, restored;
} State;

static int submit(State *s, const int32_t *dirty) {
    return rune_win_cpu_submit(s->window, (const uint8_t *)s->pixels,
        (size_t)s->width * s->height * 4, s->width, s->height, s->width * 4,
        dirty, dirty != NULL, 0, NULL, dirty, dirty != NULL, 1);
}

static int32_t dispatch(void *context, const RuneWinEvent *event) {
    State *s = (State *)context;
    if (event->kind == RUNE_WIN_CPU_REPLAY) {
        assert(rune_win_cpu_uncovered(s->window));
        s->restored++;
    }
    if (event->kind == RUNE_WIN_FRAME && s->pixels) {
        s->frames++;
        if (s->nested) {
            s->nested = 0;
            SendMessageW((HWND)rune_win_hwnd(s->window), WM_PAINT, 0, 0);
        }
        if (s->submitting) assert(submit(s, NULL) == 1);
    }
    return -1;
}

static void expose(State *s, COLORREF expected, int nested) {
    int before = s->frames;
    HWND hwnd = (HWND)rune_win_hwnd(s->window);
    HDC dc = GetDC(hwnd);
    assert(dc && SetPixel(dc, 1, 2, RGB(0, 0, 0)) == RGB(0, 0, 0));
    assert(GdiFlush());
    ReleaseDC(hwnd, dc);
    RECT gap = {1, 2, 2, 3};
    s->nested = nested;
    assert(InvalidateRect(hwnd, &gap, FALSE) && UpdateWindow(hwnd));
    assert(s->frames == before + 1);
    dc = GetDC(hwnd);
    assert(dc && GetPixel(dc, 1, 2) == expected);
    ReleaseDC(hwnd, dc);
}

int main(void) {
    char error[256] = {0};
    State s = {0};
    s.window = rune_win_create_cpu((const uint16_t *)L"Rune DIB exposure", 180, 140,
                                   1, 1, 0, error, sizeof(error));
    if (!s.window) { fprintf(stderr, "%s\n", error); return 1; }
    HWND hwnd = (HWND)rune_win_hwnd(s.window);
    rune_win_enable_redraw_turns(s.window);
    rune_win_start(s.window, &s, dispatch, 1, 1);
    RECT client;
    assert(GetClientRect(hwnd, &client));
    s.width = client.right;
    s.height = client.bottom;
    assert(s.width > 10 && s.height > 10);
    s.pixels = calloc((size_t)s.width * s.height, 4);
    assert(s.pixels);
    s.pixels[2 * s.width + 1] = 0xffc78439;
    assert(submit(&s, NULL) == 1);
    UpdateWindow(hwnd);
    assert(submit(&s, NULL) == 3);
    assert(rune_win_cpu_uncovered(s.window));
    s.restored = 0;
    expose(&s, RGB(199, 132, 57), 0);
    int32_t dirty[4] = {1, 2, 2, 3};
    s.pixels[2 * s.width + 1] = 0xff245e67;
    assert(submit(&s, dirty) == 2);
    // A compositor exposure requires restoration even when Swift produces no
    // frame and the asynchronous blit is still using the front DIB.
    expose(&s, RGB(36, 94, 103), 0);
    s.submitting = 1;
    s.pixels[2 * s.width + 1] = 0xff00aa54;
    expose(&s, RGB(0, 170, 84), 1);
    assert(s.restored == 2);
    // A second request inside WM_PAINT must remain queued for the outer pump.
    assert(rune_win_has_redraw(s.window));
    s.pixels[2 * s.width + 1] = 0xff778899;
    assert(submit(&s, dirty) == 2);
    free(s.pixels);
    s.pixels = NULL;
    rune_win_destroy(s.window);
    puts("Passed retained HWND expose, asynchronous repair, nested redraw, and teardown.");
    return 0;
}
