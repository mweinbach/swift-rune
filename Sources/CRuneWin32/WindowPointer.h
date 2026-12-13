#ifndef RUNE_WIN_WINDOW_POINTER_H
#define RUNE_WIN_WINDOW_POINTER_H
#include <limits.h>
#include <math.h>

// Raw Input mouse registration is process-wide. Leave an embedding
// application's existing registration alone and only retire our own.
static HWND raw_pointer_owner;
static HWND clip_owner;
static RECT applied_clip;

static int mouse_is_registered(HWND *owner) {
    UINT count = 0;
    if (GetRegisteredRawInputDevices(NULL, &count, sizeof(RAWINPUTDEVICE)) == (UINT)-1) return -1;
    if (!count) return 0;
    RAWINPUTDEVICE *devices = calloc(count, sizeof *devices);
    if (!devices) return -1;
    UINT result = GetRegisteredRawInputDevices(devices, &count, sizeof *devices);
    int found = result == (UINT)-1 ? -1 : 0;
    if (!found) {
        for (UINT i = 0; i < result; ++i) {
            if (devices[i].usUsagePage == 1 && devices[i].usUsage == 2) {
                *owner = devices[i].hwndTarget;
                found = 1;
                break;
            }
        }
    }
    free(devices);
    return found;
}

int rune_win_raw_motion(RuneWinWindow *w, int enabled) {
    if (!w || !w->hwnd) return 0;
    if (!enabled && raw_pointer_owner != w->hwnd) return 1;
    HWND existing = NULL;
    const int registered = mouse_is_registered(&existing);
    if (registered < 0) return 0;
    if (registered && (!raw_pointer_owner || existing != raw_pointer_owner)) {
        raw_pointer_owner = NULL;
        return !enabled;
    }
    if (enabled && (GetFocus() != w->hwnd || !IsWindowVisible(w->hwnd))) return 0;
    RAWINPUTDEVICE request = {1, 2, enabled ? 0 : RIDEV_REMOVE, enabled ? w->hwnd : NULL};
    if (!RegisterRawInputDevices(&request, 1, sizeof request)) return 0;
    raw_pointer_owner = request.hwndTarget;
    return 1;
}

int rune_win_pointer_position(RuneWinWindow *w, double x, double y) {
    if (!w || !w->hwnd || !isfinite(x) || !isfinite(y)) return 0;
    POINT origin = {0, 0};
    if (!ClientToScreen(w->hwnd, &origin)) return 0;
    double scale = dpi_for(w->hwnd) / 96.0;
    x = origin.x + round(x * scale);
    y = origin.y + round(y * scale);
    if (x < INT_MIN || x > INT_MAX || y < INT_MIN || y > INT_MAX) return 0;
    return SetCursorPos((int)x, (int)y) != 0;
}

int rune_win_pointer_grab(RuneWinWindow *w, int mode) {
    if (!w || !w->hwnd) return 0;
    if (mode == 0) {
        w->pointer_grab = 0;
        if (clip_owner != w->hwnd) return 1;
        RECT current;
        clip_owner = NULL;
        if (GetClipCursor(&current) && !EqualRect(&current, &applied_clip)) return 1;
        return ClipCursor(NULL) != 0;
    }
    if ((mode != 1 && mode != 2) || GetFocus() != w->hwnd ||
        !IsWindowVisible(w->hwnd) || IsIconic(w->hwnd)) return 0;
    RECT rect;
    if (!GetClientRect(w->hwnd, &rect) || IsRectEmpty(&rect)) return 0;
    POINT origin = {0, 0};
    if (!ClientToScreen(w->hwnd, &origin)) return 0;
    OffsetRect(&rect, origin.x, origin.y);
    if (mode == 2) {
        POINT position;
        if (!GetCursorPos(&position)) return 0;
        rect.left = position.x < rect.left ? rect.left : position.x >= rect.right ? rect.right - 1 : position.x;
        rect.top = position.y < rect.top ? rect.top : position.y >= rect.bottom ? rect.bottom - 1 : position.y;
        rect.right = rect.left + 1;
        rect.bottom = rect.top + 1;
    }
    if (!ClipCursor(&rect)) return 0;
    clip_owner = w->hwnd;
    if (!GetClipCursor(&applied_clip)) applied_clip = rect;
    w->pointer_grab = mode;
    return 1;
}

static void refresh_pointer_clip(RuneWinWindow *w) {
    if (w->pointer_grab && clip_owner == w->hwnd) {
        if (!rune_win_pointer_grab(w, w->pointer_grab)) rune_win_pointer_grab(w, 0);
    }
}

static void receive_raw_mouse(RuneWinWindow *w, LPARAM input) {
    if (raw_pointer_owner != w->hwnd || GetFocus() != w->hwnd) return;
    RAWINPUT data;
    UINT bytes = sizeof data;
    UINT size = GetRawInputData((HRAWINPUT)input, RID_INPUT, &data, &bytes, sizeof(RAWINPUTHEADER));
    if (size == (UINT)-1 || size < sizeof(RAWINPUTHEADER) + sizeof(RAWMOUSE) ||
        data.header.dwType != RIM_TYPEMOUSE || (data.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE)) return;
    if (data.data.mouse.lLastX || data.data.mouse.lLastY) {
        if (emit(w, (RuneWinEvent){ .kind = RUNE_WIN_RELATIVE_MOTION, .dpi = dpi_for(w->hwnd),
             .x = data.data.mouse.lLastX, .y = data.data.mouse.lLastY })) ask_redraw(w);
    }
}
#endif
