// Link to CRuneWin32. Run on an interactive window station or a private Wine desktop.
// Swift Win32SizingTests covers the actual rectangle projection. The native callback
// here checks the proposed RECT, edge code, chrome, limits and writeback contract.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include "CRuneWin32.h"

static unsigned sizing_count, pos_count;
static WINDOWPOS position;
static DWORD edge;
static int chrome_width, chrome_height, max_width;
static UINT dpi;
static RECT proposed = {21, 43, 525, 301};

static void adjust(int32_t *rect, uint32_t code, int32_t dx, int32_t dy, float width, float height,
                   int32_t min_w, int32_t min_h, int32_t max_w, int32_t max_h) {
    assert(code == edge && dx == chrome_width && dy == chrome_height);
    assert(width == 16 && height == 9);
    assert(min_w == MulDiv(128, dpi, 96) && min_h == MulDiv(72, dpi, 96));
    assert(max_w == MulDiv(max_width, dpi, 96) && max_h == MulDiv(360, dpi, 96));
    assert(rect[0] == proposed.left && rect[1] == proposed.top &&
           rect[2] == proposed.right && rect[3] == proposed.bottom);
    rect[0] = 45;
    rect[1] = 67;
    rect[2] = 45 + 320 + dx;
    rect[3] = 67 + 180 + dy;
    ++sizing_count;
}

static LRESULT CALLBACK observe(HWND hwnd, UINT message, WPARAM w, LPARAM l, UINT_PTR id, DWORD_PTR context) {
    (void)id;
    (void)context;
    if (message == WM_WINDOWPOSCHANGING) {
        position = *(WINDOWPOS *)l;
        ++pos_count;
    }
    return DefSubclassProc(hwnd, message, w, l);
}

static int32_t dispatch(void *context, const RuneWinEvent *event) {
    (void)context;
    (void)event;
    return 1;
}

static LRESULT hit(HWND hwnd, int x, int y) {
    POINT point = {x, y};
    assert(ClientToScreen(hwnd, &point));
    return SendMessageW(hwnd, WM_NCHITTEST, 0, MAKELPARAM(point.x, point.y));
}

static void run(int custom, int borderless) {
    char error[256] = {0};
    RuneWinWindow *w = rune_win_create_cpu((const uint16_t *)L"Rune frame", 520, 300,
                                           128, 72, 0, error, sizeof(error));
    if (!w) fprintf(stderr, "%s\n", error);
    assert(w);
    HWND hwnd = (HWND)rune_win_hwnd(w);
    rune_win_configure(w, (RuneWinOptions){.resizable = 1, .minimizable = 1, .closable = 1,
                                          .borderless = borderless});
    RuneWinCaption caption = {0};
    if (custom) assert(rune_win_caption(w, 42, 0, &caption));
    RuneWinPlacement p;
    uint32_t ow, oh;
    // No display or HWND access succeeds once the handle has been detached.
    assert(!rune_win_frame_geometry(NULL, &p, NULL, NULL));
    assert(!rune_win_frame_geometry(w, NULL, &ow, &oh));
    assert(rune_win_frame_geometry(w, &p, &ow, &oh) && !p.visible && p.display);
    double scale = p.scale;
    assert(scale > 0);
    rune_win_start(w, NULL, dispatch, 1, 1);
    assert(SetWindowSubclass(hwnd, observe, 1, 0));
    pos_count = 0;
    rune_win_set_outer_frame(w, 37, 44, 546, 341);
    assert(pos_count == 1 && (position.flags & SWP_NOACTIVATE));
    assert(!(position.flags & (SWP_NOSIZE | SWP_NOMOVE)));
    assert(rune_win_frame_geometry(w, &p, &ow, &oh) && p.visible);
    assert(p.x == 37 && p.y == 44 && ow == 546 && oh == 341);
    assert(p.display_width && p.display_height && p.scale == scale);
    if (custom) assert(p.content_y == p.y);
    pos_count = 0;
    rune_win_set_outer_frame(w, p.x, p.y, ow, oh);
    assert(pos_count == 0);
    rune_win_set_outer_frame(w, 40, 50, ow, oh);
    assert(pos_count == 1 && (position.flags & SWP_NOSIZE));
    rune_win_set_outer_frame(w, 40, 50, 512, 300);
    assert(pos_count == 2 && (position.flags & SWP_NOMOVE));
    rune_win_place_frame(w, 1, 60, 70, 1, 480, 270);
    assert(pos_count == 3 && !(position.flags & (SWP_NOSIZE | SWP_NOMOVE)));
    assert(rune_win_frame_geometry(w, &p, &ow, &oh));
    assert(p.x == 60 && p.y == 70 && p.width == (uint32_t)(480 * scale + 0.5) && p.height == (uint32_t)(270 * scale + 0.5));
    chrome_width = (int)ow - (int)p.width;
    chrome_height = (int)oh - (int)p.height;
    if (borderless) assert(!chrome_width && !chrome_height);

    // Suppressed edges do not call through to the Swift sizing callback.
    RECT rect = proposed;
    sizing_count = 0;
    SendMessageW(hwnd, WM_SIZING, WMSZ_RIGHT, (LPARAM)&rect);
    rune_win_set_aspect_ratio(w, 16, 9, adjust);
    SendMessageW(hwnd, WM_SIZING, 0, (LPARAM)&rect);
    SendMessageW(hwnd, WM_SIZING, 9, (LPARAM)&rect);
    SendMessageW(hwnd, WM_SIZING, WMSZ_RIGHT, 0);
    assert(!sizing_count && EqualRect(&rect, &proposed));
    dpi = GetDpiForWindow(hwnd);
    for (edge = 1; edge <= 8; ++edge) {
        max_width = edge % 2 ? 640 : 0;
        rune_win_set_size_limits(w, 128, 72, max_width, 360);
        rect = proposed;
        assert(SendMessageW(hwnd, WM_SIZING, edge, (LPARAM)&rect));
        assert(sizing_count == edge && rect.left == 45 && rect.top == 67);
        assert(rect.right == 365 + chrome_width && rect.bottom == 247 + chrome_height);
    }
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
    SetWindowLongPtrW(hwnd, GWL_STYLE, style | WS_MAXIMIZE);
    assert(IsZoomed(hwnd));
    rect = proposed;
    SendMessageW(hwnd, WM_SIZING, WMSZ_RIGHT, (LPARAM)&rect);
    assert(EqualRect(&rect, &proposed) && sizing_count == 8);
    // Reapplying the same frame while maximized still restores the style.
    pos_count = 0;
    rune_win_set_outer_frame(w, p.x, p.y, ow, oh);
    assert(!IsZoomed(hwnd) && pos_count == 1 && (position.flags & SWP_FRAMECHANGED));
    assert(GetWindowLongPtrW(hwnd, GWL_STYLE) == style);
    rune_win_set_aspect_ratio(w, 0, 0, NULL);
    rect = proposed;
    SendMessageW(hwnd, WM_SIZING, WMSZ_RIGHT, (LPARAM)&rect);
    assert(EqualRect(&rect, &proposed));

    RuneWinDragHit regions[] = {{24, 0, 60, 46, 0}, {0, 0, 500, 46, 1}};
    assert(rune_win_set_drag_hits(w, regions, 2));
    regions[1].drag = 0; // native frame owns a snapshot
    assert(hit(hwnd, (int)(86 * scale), (int)(24 * scale)) == HTCAPTION);
    assert(hit(hwnd, (int)(34 * scale), (int)(24 * scale)) == HTCLIENT);
    assert(hit(hwnd, (int)(34 * scale), (int)(55 * scale)) == HTCLIENT);
    if (custom) {
        assert(hit(hwnd, (int)(100 * scale), 1) == HTTOP);
        assert(hit(hwnd, (int)p.width - 16, (int)(24 * scale)) == HTCLOSE);
        assert(rune_win_caption_controls(w, 42, 0, 0, &caption));
        assert(hit(hwnd, (int)p.width - 16, (int)(24 * scale)) == HTCAPTION);
    }
    assert(rune_win_set_drag_hits(w, NULL, 0));
    assert(hit(hwnd, (int)(86 * scale), (int)(24 * scale)) == HTCLIENT);
    RemoveWindowSubclass(hwnd, observe, 1);
    assert(DestroyWindow(hwnd));
    assert(!rune_win_frame_geometry(w, &p, &ow, &oh));
    assert(!rune_win_set_drag_hits(w, regions, 2));
    rune_win_destroy(w);
}

int main(void) {
    run(0, 0);
    run(0, 1);
    run(1, 0);
    puts("Passed ordinary, borderless and custom Win32 frames, sizing, placement and caption regions.");
    return 0;
}
