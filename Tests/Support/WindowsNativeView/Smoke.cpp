// Build with NativeView.cpp and user32.lib gdi32.lib comctl32.lib.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <cassert>
#include "RuneNativeView.h"

struct Events {
    unsigned clicks = 0, exits = 0, entries = 0, refused = 0;
    uint64_t active = 0, seq = 0;
    bool occupied = false;
};

void event(void *context, uint64_t id, int32_t kind, uint64_t value) {
    auto &e = *static_cast<Events *>(context);
    switch (kind) {
    case RUNE_VIEW_CLICKED: ++e.clicks; e.active = id; break;
    case RUNE_VIEW_ENTERED: ++e.entries; e.active = id; e.seq = value; break;
    case RUNE_VIEW_REFUSED: ++e.refused; e.seq = value; break;
    case RUNE_VIEW_TABBED_OUT: ++e.exits; break;
    case RUNE_VIEW_CHILDREN_CHANGED: e.occupied = value != 0; break;
    }
}

void pump() {
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

HWND window() {
    HWND hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"Rune child view test",
                                WS_POPUP | WS_VISIBLE, -5000, -5000, 320, 240, nullptr, nullptr,
                                GetModuleHandleW(nullptr), nullptr);
    assert(hwnd);
    return hwnd;
}

int main() {
    Events a, b, events;
    InitCommonControls();
    auto sa = rune_win_view_create(1, &a, event);
    auto sb = rune_win_view_create(2, &b, event);
    HWND body = static_cast<HWND>(rune_win_view_handle(sa));
    HWND clip = reinterpret_cast<HWND>(rune_win_view_clip(sa));
    HWND second = reinterpret_cast<HWND>(rune_win_view_clip(sb));
    assert(body && GetParent(body) == clip && second && !rune_win_view_attached(sa, nullptr));
    HWND parked = GetParent(clip);
    assert(parked && GetParent(second) == parked && !IsWindowVisible(parked));
    HWND child = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | WS_TABSTOP, 1, 2, 3, 4,
                                 body, nullptr, GetModuleHandleW(nullptr), nullptr);
    assert(child && a.occupied && rune_win_view_occupied(sa));

    HWND firstWindow = window();
    auto first = rune_win_views_create(firstWindow, &events, event);
    assert(first && rune_win_view_attach(sa, first) && rune_win_view_attach(sb, first));
    rune_win_view_set_inner(sa, -12, -20, 200, 180);
    rune_win_view_set_inner(sb, 0, 0, 80, 50);
    assert(rune_win_view_set_region(sa, 201, 181, 32));
    RuneWinViewPosition positions[] = {{sa, 10, 20, 160, 100, 1, 1}, {sb, 25, 25, 80, 50, 1, 1}};
    assert(rune_win_views_place(first, positions, 2, 1));
    assert(GetWindow(firstWindow, GW_CHILD) == second);
    RECT size{};
    assert(GetClientRect(child, &size) && size.right == 200 && size.bottom == 180);
    HRGN region = CreateRectRgn(0, 0, 0, 0);
    assert(GetWindowRgn(body, region) != ERROR);
    assert(!PtInRegion(region, 0, 0) && PtInRegion(region, 100, 90));
    DeleteObject(region);
    RuneWinViewPosition reversed[] = {{sb, 0, 0, 0, 0, 0, 0}, {sa, 0, 0, 0, 0, 0, 0}};
    assert(rune_win_views_place(first, reversed, 2, 1));
    uintptr_t order[4] = {};
    assert(rune_win_views_order(first, order, 4) >= 2 && order[0] == rune_win_view_clip(sa));

    SetFocus(firstWindow);
    rune_win_views_enter(first, 1, 0, 17);
    pump();
    assert(events.entries == 1 && events.active == 1 && events.seq == 17 && GetFocus() == child);
    assert(rune_win_views_focused(first));
    SendMessageW(body, WM_KEYDOWN, VK_TAB, 0);
    assert(events.exits == 1);
    rune_win_view_set_enabled(sa, 0);
    pump();
    assert(!IsWindowEnabled(clip) && (GetWindowLongPtrW(clip, GWL_EXSTYLE) & WS_EX_TRANSPARENT));
    assert(SendMessageW(clip, WM_NCHITTEST, 0, 0) == HTTRANSPARENT);
    assert(!rune_win_views_focused(first));
    rune_win_views_enter(first, 1, 1, 18);
    pump();
    assert(events.refused == 1 && events.seq == 18);
    rune_win_view_set_enabled(sa, 1);
    SetFocus(firstWindow);
    SetFocus(child);
    pump();
    assert(events.clicks == 1 && events.active == 1);

    HWND nextWindow = window();
    auto next = rune_win_views_create(nextWindow, &events, event);
    assert(next && rune_win_view_attach(sa, next));
    rune_win_view_detach(sa, first);
    assert(GetParent(clip) == nextWindow && IsWindow(child));
    DestroyWindow(firstWindow);
    assert(GetParent(second) == parked && IsWindow(second));
    rune_win_views_destroy(first);
    DestroyWindow(nextWindow);
    assert(GetParent(clip) == parked && IsWindow(body) && IsWindow(child));
    rune_win_views_destroy(next);
    DestroyWindow(child);
    assert(!a.occupied && !rune_win_view_occupied(sa));
    rune_win_view_destroy(sa);
    assert(!IsWindow(clip) && !IsWindow(body));
    rune_win_view_destroy(sb);
    assert(!IsWindow(second) && !IsWindow(parked));
    return 0;
}
#endif
