#ifdef _WIN32

#define WIN32_LEAN_AND_MEAN
#define UNICODE
#define _UNICODE
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <windowsx.h>
#include <dwmapi.h>
#include <imm.h>
#include <shellapi.h>
#include <shlobj.h>
#include "LazyGL.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "CRuneWin32.h"
#include "CRuneProcwatch.h"
#include "Drop.h"
#include "WindowKeyboard.h"
#include "WindowLifecycle.h"
#include "WindowShow.h"
#include "WindowResize.h"
#include "WindowIme.h"
#include "WinIcon.h"
#include "Touchpad.h"
#include "WindowRedraw.h"
#include "CustomFrame.h"
#include "CpuDib.h"
#include "PaintWake.h"
#include "CpuPaceTimer.h"
#include "WGLWorker.h"
#include "WGLHandover.h"
#include "PresentDXGI.h"


static UINT taskbar_created, explorer_restarted;
static _Thread_local RuneWinWindow *painting_window;
static _Thread_local unsigned input_windows_awaiting_frame;
static _Thread_local int waiting_for_messages, dispatch_depth;

BOOL rune_win_idle_for_session(void) { return waiting_for_messages && !dispatch_depth; }
int32_t rune_win_runtime_idle(void) { return rune_win_idle_for_session(); }
void rune_win_enter_callback(void) { ++dispatch_depth; }
void rune_win_leave_callback(void) { --dispatch_depth; }
static INIT_ONCE boot_once = INIT_ONCE_STATIC_INIT;
static LARGE_INTEGER boot_ticks, boot_frequency;
static double boot_offset_ms;

static BOOL CALLBACK init_boot_clock(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once; (void)parameter; (void)context;
    wchar_t enabled[2];
    if (GetEnvironmentVariableW(L"RUNE_BOOT_PROFILE", enabled, 2) != 1 || enabled[0] != L'1') return TRUE;
    FILETIME creation, exit_time, kernel, user, wall;
    if (!GetProcessTimes(GetCurrentProcess(), &creation, &exit_time, &kernel, &user)) return TRUE;
    GetSystemTimePreciseAsFileTime(&wall);
    QueryPerformanceCounter(&boot_ticks);
    ULARGE_INTEGER start = {.LowPart = creation.dwLowDateTime, .HighPart = creation.dwHighDateTime};
    ULARGE_INTEGER now = {.LowPart = wall.dwLowDateTime, .HighPart = wall.dwHighDateTime};
    if (now.QuadPart >= start.QuadPart) boot_offset_ms = (double)(now.QuadPart - start.QuadPart) / 10000.0;
    QueryPerformanceFrequency(&boot_frequency);
    return TRUE;
}

double rune_win_boot_clock(void) {
    InitOnceExecuteOnce(&boot_once, init_boot_clock, NULL, NULL);
    if (!boot_frequency.QuadPart) return -1;
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    return boot_offset_ms + 1000.0 * (double)(now.QuadPart - boot_ticks.QuadPart) / (double)boot_frequency.QuadPart;
}

double rune_win_boot_end(const char *phase, double start_ms) {
    if (start_ms < 0) return -1;
    double now = rune_win_boot_clock();
    fprintf(stderr, "[rune.boot] phase=%s phase_ms=%.3f process_ms=%.3f\n", phase, now - start_ms, now);
    fflush(stderr);
    return now;
}

static const wchar_t class_name[] = L"RuneSwiftOpenGLWindow";
enum { gpu_ready_message = WM_APP + 0x7b8 };
enum { frame_timer = 1, rest_timer = 2, ready_timer = 3, resize_timer = 4, modal_timer = 5, overlay_timer = 0x52554f56, presentation_timer = 0x52555043,
       rest_wake_timer = 0x52555257, overlay_message = WM_APP + 0x7b4, wake_message = WM_APP + 0x103 };

// System-managed is used by embedders with their own message pump. Stock desktop
// windows finish every Rune turn through rune_win_end_redraw_turn.
enum RuneRedraw { redraw_system, redraw_idle, redraw_asked, redraw_painting, redraw_again, redraw_wants };

static const GUID rune_battery_saving = {0xe00958c0,0xc213,0x4ace,{0xac,0x77,0xfe,0xcc,0xed,0x2e,0xee,0xa5}};
static const GUID rune_energy_saving = {0x550e8400,0xe29b,0x41d4,{0xa7,0x16,0x44,0x66,0x55,0x44,0x00,0x00}};

struct RuneWinWindow {
    HWND hwnd;
    HICON small_icon, big_icon;
    void *settings;
    HPOWERNOTIFY material_power[2];
    int material_power_started, material_savers;
    HDC dc;
    HGLRC gl;
    HWND gl_child;
    RuneWinDib dib;
    RunePaintWake paint_wake;
    RuneCpuPaceTimer cpu_pace;
    UINT dib_dpi;
    RuneWGLWorker *worker;
    RuneWGLCover *cover;
    int cpu_first, handed, gpu_failed;
    void *context;
    RuneWinDispatch dispatch;
    int32_t min_width, min_height, max_width, max_height;
    float aspect_width, aspect_height;
    RuneWinSizingAdjust adjust_sizing;
    RuneWinDragHit *drag_hits;
    size_t drag_count;
    RuneWinLifecycle lifecycle;
    enum RuneRedraw redraw;
    int redraw_reason;
    int painting_timer, slot_timer;
    LARGE_INTEGER first_ask;
    LONGLONG starve_ticks;
    int defer_startup_hooks;
    uint64_t input_generation, painting_input_generation;
    BOOL input_frame_pending;
    RuneDXGIPresenter *dxgi;
    uint64_t dxgi_epoch;
    int checked_dxgi, vsync, vsync_requested;
    int transparent, video_transparent, dxgi_transparent, dxgi_topmost, composition_topmost;
    int replace_visual, rebinding_visual, prefer_hwnd, direct_warp_hwnd;
    int32_t refresh_hz;
    ULONGLONG refresh_expires;
    HMONITOR last_monitor;
    int maximize_on_show, fullscreen, no_activate, skip_taskbar;
    DWORD windowed_style, windowed_edges;
    RECT windowed_rect;
    WINDOWPLACEMENT windowed_placement;
    int in_size_move, resize_sync, sizing_command;
    int pointer_grab;
    int click_through, overlay, overlay_keys, overlay_omit_layered;
    RuneWinMenuQueryScope menu_query;
    int popup;
    RuneWinWindow *retired_next;
    LONG_PTR added_input_styles, added_window_styles, removed_window_styles;
    uint8_t opacity_inverse, opacity_zero;
    int context_failed, running, tracking_mouse, buttons, visible, translated_key;
    int managed_context, pending_context_loss, context_released;
    int pending_activation;
    RuneTouchpad *touchpad;
    RuneWinEvent contacts[16];
    size_t contact_count;
    RuneWinIme ime;
    UINT wheel_lines, wheel_chars;
    int wheel_cached;
    HCURSOR cursor, custom_cursor;
};

// A popup can dismiss itself from its input callback. WindowProc still uses
// its native state after emit(), so free it only after dispatch unwinds.
static _Thread_local RuneWinWindow *retired_popups;
static void drain_retired_popups(void) {
    while (!dispatch_depth && retired_popups) {
        RuneWinWindow *w = retired_popups;
        retired_popups = w->retired_next;
        rune_win_destroy(w);
    }
}

static UINT redraw_flags(const RuneWinWindow *w) {
    // Internal paints carry the next frame without invalidating the retained DIB.
    // Genuine exposures still arrive in PAINTSTRUCT.rcPaint.
    return w->cpu_first && !w->handed ? RDW_INTERNALPAINT : RDW_INVALIDATE;
}

#include "WindowImePolicy.h"
_Static_assert(WM_IME_STARTCOMPOSITION == rune_ime_start && WM_IME_COMPOSITION == rune_ime_composition &&
               WM_IME_NOTIFY == rune_ime_notify_message && IMN_OPENCANDIDATE == rune_ime_candidate_open &&
               IMN_CHANGECANDIDATE == rune_ime_candidate_change &&
               ISC_SHOWUICOMPOSITIONWINDOW == UINT32_C(0x80000000), "Win32 IME policy constants");

static BOOL layout_requires_ime(HKL layout) {
    const unsigned int primary = ((UINT_PTR)layout & 0x03ffu);
    return primary == LANG_CHINESE || primary == LANG_JAPANESE || primary == LANG_KOREAN || ImmIsIME(layout);
}

static void cancel_focused_composition(HWND hwnd) {
    // The default input context can be shared by windows on this thread.
    if (GetFocus() != hwnd) return;
    HIMC imc = ImmGetContext(hwnd);
    if (!imc) return;
    if (ImmGetCompositionStringW(imc, GCS_COMPSTR, NULL, 0) > 0)
        ImmNotifyIME(imc, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
    ImmReleaseContext(hwnd, imc);
}

static int tracks_cpu_paint(const RuneWinWindow *w) {
    return w->cpu_first && !w->overlay && !w->handed;
}

static void finish_internal_paint(RuneWinWindow *w) {
    if (!rune_paint_step(&w->paint_wake, RunePaintEnd, 0)) return;
    if (!w->running || !tracks_cpu_paint(w) ||
        !RedrawWindow(w->hwnd, NULL, NULL, RDW_INTERNALPAINT | RDW_NOCHILDREN))
        rune_paint_step(&w->paint_wake, RunePaintDrop, 0);
}

static void ask_redraw(RuneWinWindow *w) {
    if (!w->hwnd) return;
    // A paint requested while a timer is waiting for DXGI must not be
    // swallowed as a quiet timer, even if the signal comes in later.
    w->slot_timer = 0;
    w->redraw_reason = 0;
    switch (w->redraw) {
    case redraw_painting:
    case redraw_again:
        w->redraw = redraw_again;
        if (tracks_cpu_paint(w) && w->paint_wake.depth)
            rune_paint_step(&w->paint_wake, RunePaintRequest, 0);
        return;
    case redraw_idle:
    case redraw_wants:
        QueryPerformanceCounter(&w->first_ask);
        w->redraw = redraw_asked;
        break;
    case redraw_asked:
        return;
    case redraw_system:
        break;
    }
    if (tracks_cpu_paint(w)) {
        if (rune_paint_step(&w->paint_wake, RunePaintRequest, 0) &&
            !RedrawWindow(w->hwnd, NULL, NULL, RDW_INTERNALPAINT | RDW_NOCHILDREN)) {
            rune_paint_step(&w->paint_wake, RunePaintDrop, 0);
            if (w->redraw == redraw_asked) w->redraw = redraw_wants;
        }
    } else if (w->cpu_first) RedrawWindow(w->hwnd, NULL, NULL, redraw_flags(w) | RDW_NOCHILDREN);
    else InvalidateRect(w->hwnd, NULL, FALSE);
}

static void context_activation_failed(RuneWinWindow *w) {
    if (w->cpu_first) w->gpu_failed = 1;
    else if (w->managed_context) w->pending_context_loss = 1;
    else w->context_failed = 1;
    if (!w->context_failed && painting_window != w) ask_redraw(w);
}

// Only an independently requested timer or app update can be quiet.
// A coalesced native redraw, including a resize, always forces a paint.
static void ask_resting_redraw(RuneWinWindow *w, int reason) {
    int idle = w->redraw == redraw_idle;
    ask_redraw(w);
    if (idle && w->redraw == redraw_asked) w->redraw_reason = reason;
}

void rune_win_enable_redraw_turns(RuneWinWindow *w) {
    if (w->redraw == redraw_system) {
        LARGE_INTEGER frequency;
        QueryPerformanceFrequency(&frequency);
        w->starve_ticks = (frequency.QuadPart * 16 + 999) / 1000;
        w->redraw = redraw_idle;
        SetPropW(w->hwnd, RUNE_REDRAW_PROPERTY, (HANDLE)1);
    }
}

static void clear_input_frame(RuneWinWindow *w) {
    if (w->input_frame_pending) {
        w->input_frame_pending = FALSE;
        --input_windows_awaiting_frame;
    }
}

int32_t rune_win_end_redraw_turn(RuneWinWindow *w, int32_t uncovered) {
    if (!uncovered || !w->running) clear_input_frame(w);
    if (!w->running) return 0;
    if (w->redraw == redraw_wants) {
        ask_redraw(w);
    } else if (w->redraw == redraw_asked && uncovered) {
        LARGE_INTEGER now;
        QueryPerformanceCounter(&now);
        if (now.QuadPart - w->first_ask.QuadPart >= w->starve_ticks && IsWindowVisible(w->hwnd) && !IsIconic(w->hwnd)) {
            // WM_PAINT normally loses to posted input and to a busy window ahead of us.
            // Service this window's real update region now; BeginPaint consumes it once.
            RedrawWindow(w->hwnd, NULL, NULL, redraw_flags(w) | RDW_UPDATENOW | RDW_NOCHILDREN);
            BOOL painted = w->redraw != redraw_asked;
            // This can be the last busy turn before the pump sleeps. A frame requested
            // in the forced paint must leave an actual update region for GetMessage.
            if (w->running && w->redraw == redraw_wants) ask_redraw(w);
            return painted;
        }
    }
    return 0;
}

static int emit(RuneWinWindow *w, RuneWinEvent event) {
    if (!w->dispatch) return 0;
    if (w->defer_startup_hooks && w->lifecycle.presented && w->visible && w->running) {
        switch (event.kind) {
        case RUNE_WIN_MOVE: case RUNE_WIN_DOWN: case RUNE_WIN_UP: case RUNE_WIN_WHEEL:
        case RUNE_WIN_TOUCH_DOWN: case RUNE_WIN_TOUCH_MOVE: case RUNE_WIN_TOUCH_UP: case RUNE_WIN_TOUCH_CANCEL:
        case RUNE_WIN_PEN_HOVER:
        case RUNE_WIN_KEY_DOWN: case RUNE_WIN_KEY_UP: case RUNE_WIN_CHAR:
        case RUNE_WIN_IME_PREEDIT: case RUNE_WIN_IME_COMMIT:
            if ((event.kind == RUNE_WIN_IME_PREEDIT || event.kind == RUNE_WIN_IME_COMMIT) && !event.length) break;
            ++w->input_generation;
            if (!w->input_frame_pending) {
                w->input_frame_pending = TRUE;
                ++input_windows_awaiting_frame;
            }
            break;
        default: break;
        }
    }
    rune_win_enter_callback();
    int result = w->dispatch(w->context, &event);
    rune_win_leave_callback();
    return result;
}

static UINT dpi_for(HWND hwnd) {
    UINT dpi = GetDpiForWindow(hwnd);
    return dpi ? dpi : USER_DEFAULT_SCREEN_DPI;
}

#include "WindowPointer.h"

RuneWinTouchMetrics rune_win_touch_metrics(void) {
    RuneWinTouchMetrics metrics = {
        .max_touches = GetSystemMetrics(SM_MAXIMUMTOUCHES),
        .slate_mode = GetSystemMetrics(SM_CONVERTIBLESLATEMODE),
        .mouse_present = GetSystemMetrics(SM_MOUSEPRESENT),
        .digitizer = (uint32_t)GetSystemMetrics(SM_DIGITIZER)
    };
    return metrics;
}

static void read_contact(RuneWinEvent *sample) {
    if (sample->pen) {
        POINTER_PEN_INFO pen;
        if (!GetPointerPenInfo(sample->value, &pen)) return;
        sample->pointer_mask = pen.penMask;
        sample->pen_flags = pen.penFlags;
        sample->pressure = pen.pressure;
        sample->rotation = pen.rotation;
        sample->tilt_x = pen.tiltX;
        sample->tilt_y = pen.tiltY;
    } else {
        POINTER_TOUCH_INFO finger;
        if (!GetPointerTouchInfo(sample->value, &finger)) return;
        sample->pointer_mask = finger.touchMask;
        sample->pressure = finger.pressure;
        int64_t width = (int64_t)finger.rcContact.right - finger.rcContact.left;
        int64_t height = (int64_t)finger.rcContact.bottom - finger.rcContact.top;
        sample->contact_width = width > 0 && width <= INT32_MAX ? (int32_t)width : 0;
        sample->contact_height = height > 0 && height <= INT32_MAX ? (int32_t)height : 0;
    }
}

static void touch_event(RuneWinWindow *w, size_t index, RuneWinEventKind kind) {
    RuneWinEvent sample = w->contacts[index];
    sample.kind = kind;
    // Retire the ID first. A synchronous callback may enter another window loop.
    if (kind == RUNE_WIN_TOUCH_UP || kind == RUNE_WIN_TOUCH_CANCEL)
        w->contacts[index] = w->contacts[--w->contact_count];
    emit(w, sample);
    ask_redraw(w);
}

static void cancel_contacts(RuneWinWindow *w) {
    while (w->contact_count) touch_event(w, w->contact_count - 1, RUNE_WIN_TOUCH_CANCEL);
}

static BOOL contact_message(RuneWinWindow *w, UINT msg, WPARAM wp, LPARAM lp) {
    UINT32 id = GET_POINTERID_WPARAM(wp);
    size_t index = 0;
    while (index < w->contact_count && w->contacts[index].value != id) ++index;
    BOOL held = index < w->contact_count;
    POINTER_INPUT_TYPE type;
    if (held) type = w->contacts[index].pen ? PT_PEN : PT_TOUCH;
    else if (!GetPointerType(id, &type) || (type != PT_TOUCH && type != PT_PEN)) return FALSE;
    if (msg == WM_POINTERCAPTURECHANGED || IS_POINTER_CANCELED_WPARAM(wp)) {
        if (held) touch_event(w, index, RUNE_WIN_TOUCH_CANCEL);
        return TRUE;
    }
    if (!held && type == PT_PEN && !w->contact_count && msg == WM_POINTERLEAVE) {
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_LEAVE});
        ask_redraw(w);
        return TRUE;
    }
    BOOL hover = !held && type == PT_PEN && !w->contact_count &&
                 (msg == WM_POINTERUPDATE || msg == WM_POINTERENTER) && !IS_POINTER_INCONTACT_WPARAM(wp);
    if (!hover) {
        if (msg == WM_POINTERDOWN) {
            if (held || index == sizeof(w->contacts) / sizeof(w->contacts[0])) return TRUE;
        } else if (!held || (msg != WM_POINTERUPDATE && msg != WM_POINTERUP)) return TRUE;
    }
    POINT point = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
    if (!ScreenToClient(w->hwnd, &point)) {
        if (held) touch_event(w, index, RUNE_WIN_TOUCH_CANCEL);
        return TRUE;
    }
    RuneWinEvent sample = held ? w->contacts[index] : (RuneWinEvent){.value = id, .pen = type == PT_PEN};
    sample.x = point.x;
    sample.y = point.y;
    sample.mods = modifiers();
    read_contact(&sample);
    if (hover) {
        sample.kind = RUNE_WIN_PEN_HOVER;
        if (emit(w, sample)) ask_redraw(w);
        return TRUE;
    }
    w->contacts[index] = sample;
    if (msg == WM_POINTERDOWN) ++w->contact_count;
    touch_event(w, index, msg == WM_POINTERDOWN ? RUNE_WIN_TOUCH_DOWN :
                         msg == WM_POINTERUP ? RUNE_WIN_TOUCH_UP : RUNE_WIN_TOUCH_MOVE);
    return TRUE;
}

static BOOL suppress_contact_mouse(const RuneWinWindow *w) {
    // Windows tags pen/touch compatibility mouse messages with MI_WP_SIGNATURE,
    // including the button-up which can arrive after the contact has ended.
    return (!w->overlay || w->popup) && (w->contact_count || (((uint32_t)GetMessageExtraInfo() & 0xffffff00u) == 0xff515700u));
}

static LONG client_pixels(double points, UINT dpi, LONG borders) {
    double pixels = points * dpi / 96.0;
    double limit = (double)INT32_MAX - borders;
    if (!(pixels > 0)) return 0;
    return (LONG)(pixels + 0.5 < limit ? pixels + 0.5 : limit);
}

static RECT client_to_window(HWND hwnd, double w, double h, UINT dpi) {
    RECT rect = {0};
    DWORD style = hwnd ? (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE) : WS_OVERLAPPEDWINDOW;
    DWORD ex_style = hwnd ? (DWORD)GetWindowLongPtrW(hwnd, GWL_EXSTYLE) : 0;
    AdjustWindowRectExForDpi(&rect, style, hwnd && GetMenu(hwnd), ex_style, dpi);
    rune_custom_frame_adjust(hwnd, &rect, dpi);
    rect.right += client_pixels(w, dpi, rect.right - rect.left);
    rect.bottom += client_pixels(h, dpi, rect.bottom - rect.top);
    return rect;
}

static void position_event(RuneWinWindow *w) {
    if (w->popup || IsIconic(w->hwnd)) return;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    POINT origin = {0};
    if (ClientToScreen(w->hwnd, &origin))
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_POSITION, .dpi = dpi_for(w->hwnd), .x = origin.x, .y = origin.y});
    if (previous) SetThreadDpiAwarenessContext(previous);
}

static void resize_event(RuneWinWindow *w) {
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    RECT rect;
    if (GetClientRect(w->hwnd, &rect) && rect.right > 0 && rect.bottom > 0) {
        if (w->handed && !w->dxgi && w->gl_child &&
            !SetWindowPos(w->gl_child, NULL, 0, 0, rect.right, rect.bottom,
                          SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)) w->gpu_failed = 1;
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_SIZE, .dpi = dpi_for(w->hwnd),
                               .x = rect.right, .y = rect.bottom});
    }
    if (previous) SetThreadDpiAwarenessContext(previous);
}

int rune_win_drop_offer_event(RuneWinWindow *w, RuneWinEventKind kind, const RuneWinDropOffer *offer,
                              uint32_t mods, int32_t x, int32_t y) {
    if (!w) return 0;
    int effect = emit(w, (RuneWinEvent){.kind = kind, .mods = mods, .x = x, .y = y, .drop = offer});
    ask_redraw(w);
    return effect;
}

int rune_win_drop_event(RuneWinWindow *w, RuneWinEventKind kind, void *files, int32_t x, int32_t y) {
    HDROP drop = (HDROP)files;
    UINT count = drop ? DragQueryFileW(drop, 0xffffffff, NULL, 0) : 0;
    if (drop && !count) return 0;
    for (UINT i = 0; i < count; ++i) {
        UINT length = DragQueryFileW(drop, i, NULL, 0);
        wchar_t *path = calloc((size_t)length + 1, sizeof(*path));
        if (path && DragQueryFileW(drop, i, path, length + 1)) {
            emit(w, (RuneWinEvent){.kind = RUNE_WIN_DROP_FILE, .text = (uint16_t *)path, .length = length});
        }
        free(path);
    }
    int accepted = emit(w, (RuneWinEvent){.kind = kind, .x = x, .y = y});
    ask_redraw(w);
    return accepted != 0;
}

static void visibility(RuneWinWindow *w, HWND hwnd) {
    int visible = IsWindowVisible(hwnd) && !IsIconic(hwnd);
    if (w->visible != visible) {
        w->visible = visible;
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_VISIBILITY, .value = (uint32_t)visible});
    }
}

/* Match WM_MOUSEACTIVATE to the triggering client press, even when
   SetFocus synchronously dispatches other messages before the button. */
static int down_family(UINT msg) {
    switch (msg) {
    case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: return 1;
    case WM_RBUTTONDOWN: case WM_RBUTTONDBLCLK: return 2;
    case WM_MBUTTONDOWN: case WM_MBUTTONDBLCLK: return 3;
    case WM_XBUTTONDOWN: case WM_XBUTTONDBLCLK: return 4;
    default: return 0;
    }
}

int32_t rune_win_touchpad_install(RuneWinWindow *w, void *context, RuneWinTouchpadNotify notify) {
    if (!w || !w->hwnd || !context || !notify || w->touchpad) return 0;
    HWND hwnd = w->hwnd;
    RuneTouchpad *touchpad = rune_touchpad_open(hwnd, context, notify);
    if (!touchpad) return 0;
    if (w->hwnd != hwnd || w->touchpad) {
        rune_touchpad_close(touchpad);
        return 0;
    }
    w->touchpad = touchpad;
    return 1;
}

uint32_t rune_win_touchpad_poll(RuneWinWindow *w, int32_t cancel) {
    if (w && w->touchpad) rune_touchpad_poll(w->touchpad, cancel);
    return modifiers();
}

void rune_win_touchpad_close(RuneWinWindow *w) {
    if (!w || !w->touchpad) return;
    RuneTouchpad *touchpad = w->touchpad;
    w->touchpad = NULL;
    rune_touchpad_close(touchpad);
}

int32_t rune_win_modal_timer(RuneWinWindow *w, int32_t milliseconds) {
    if (!w || !w->hwnd) return 0;
    if (milliseconds < 0) {
        KillTimer(w->hwnd, modal_timer);
        return 1;
    }
    return w->in_size_move && SetTimer(w->hwnd, modal_timer, (UINT)milliseconds, NULL) != 0;
}

int32_t rune_win_resize_timer(RuneWinWindow *w, int32_t milliseconds) {
    if (!w || !w->hwnd) return 0;
    KillTimer(w->hwnd, resize_timer);
    if (milliseconds < 0) return 1;
    return SetTimer(w->hwnd, resize_timer, (UINT)max(1, milliseconds), NULL) != 0;
}

int32_t rune_win_resize_sync(RuneWinWindow *w, RuneWinResizeCommand command) {
    if (!w || !w->hwnd || w->overlay || w->popup) return 0;
    if (command == RUNE_WIN_SYNC_ENABLE) {
        w->resize_sync = 1;
        return 1;
    }
    if (!w->resize_sync || !w->dxgi) return 0;
    if (command == RUNE_WIN_SYNC_ELIGIBLE || command == RUNE_WIN_SYNC_BEGIN) {
        if (!w->in_size_move || w->fullscreen || w->transparent ||
            w->gpu_failed || w->pending_context_loss || (w->cpu_first && !w->handed) ||
            !IsWindowVisible(w->hwnd) || IsIconic(w->hwnd) ||
            (GetWindowLongPtrW(w->hwnd, GWL_EXSTYLE) & WS_EX_LAYERED)) return 0;
    }
    return rune_dxgi_resize_sync(w->dxgi, command);
}

BOOL rune_win_preserve_client(HWND hwnd) {
    RuneWinWindow *w = (RuneWinWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    return w && w->in_size_move && rune_win_resize_sync(w, RUNE_WIN_SYNC_ACTIVE);
}

static void refresh_taskbar(RuneWinWindow *w) {
    if (w->skip_taskbar) rune_win_set_skip_taskbar(w->hwnd, 1);
}

int32_t rune_win_set_drag_hits(RuneWinWindow *w, const RuneWinDragHit *hits, size_t count) {
    if (!w || !w->hwnd || count > SIZE_MAX / sizeof(*hits) || (count && !hits)) return 0;
    size_t bytes = count * sizeof(*hits);
    if (count == w->drag_count && (!count || !memcmp(hits, w->drag_hits, bytes))) return 1;
    RuneWinDragHit *copy = count ? malloc(bytes) : NULL;
    if (copy) memcpy(copy, hits, bytes);
    // A failed refresh must never leave an old draggable rectangle over a control.
    free(w->drag_hits);
    w->drag_hits = copy;
    w->drag_count = copy ? count : 0;
    return !count || copy != NULL;
}

int rune_win_drag_hit(HWND hwnd, LONG x, LONG y) {
    RuneWinWindow *w = (RuneWinWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (!w || w->fullscreen || !w->drag_count) return HTCLIENT;
    UINT dpi = dpi_for(hwnd);
    if (!dpi) return HTCLIENT;
    float px = x / (dpi / 96.0f), py = y / (dpi / 96.0f);
    for (size_t i = 0; i < w->drag_count; ++i) {
        const RuneWinDragHit *hit = &w->drag_hits[i];
        if (px >= hit->left && py >= hit->top && px < hit->right && py < hit->bottom)
            return hit->drag ? HTCAPTION : HTCLIENT;
    }
    return HTCLIENT;
}

static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    RuneWinWindow *w = (RuneWinWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (msg == WM_NCCREATE) {
        w = ((CREATESTRUCTW *)lp)->lpCreateParams;
        w->hwnd = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)w);
    }
    if (!w) return DefWindowProcW(hwnd, msg, wp, lp);

    if ((taskbar_created && msg == taskbar_created) || (explorer_restarted && msg == explorer_restarted)) {
        LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
        if ((RuneWinWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA) == w) {
            if (w->skip_taskbar) refresh_taskbar(w);
            else if (msg == taskbar_created) emit(w, (RuneWinEvent){.kind = RUNE_WIN_TASKBAR_CREATED});
        }
        return result;
    }
    switch (msg) {
    case rune_request_paint:
        ask_redraw(w);
        return TRUE;
    case gpu_ready_message:
        if (w->worker && (uint32_t)wp == rune_wgl_worker_token(w->worker)) ask_redraw(w);
        return 0;
    case WM_WTSSESSION_CHANGE:
        if (w->lifecycle.registered) {
            if (wp == 7) emit(w, (RuneWinEvent){.kind = RUNE_WIN_SESSION_LOCK});
            else if (wp == 1 || wp == 2 || wp == 3 || wp == 4 || wp == 8) {
                w->refresh_expires = 0;
                emit(w, (RuneWinEvent){.kind = RUNE_WIN_SESSION_CHANGE, .value = (uint32_t)wp});
            }
        }
        if (w->material_power_started) PostMessageW(hwnd, WM_SETTINGCHANGE, 0, 0);
        break;
    case WM_POWERBROADCAST:
        if (w->material_power_started && wp == PBT_POWERSETTINGCHANGE && lp) {
            const POWERBROADCAST_SETTING *change = (const POWERBROADCAST_SETTING *)lp;
            int mask = IsEqualGUID(&change->PowerSetting, &rune_battery_saving) ? 1 :
                       IsEqualGUID(&change->PowerSetting, &rune_energy_saving) ? 2 : 0;
            if (mask && change->DataLength >= sizeof(DWORD)) {
                DWORD enabled;
                memcpy(&enabled, change->Data, sizeof(enabled));
                int was = w->material_savers;
                if (enabled) w->material_savers |= mask;
                else w->material_savers &= ~mask;
                if (!!was != !!w->material_savers) PostMessageW(hwnd, WM_SETTINGCHANGE, 0, 0);
            }
        }
        break;
    case WM_NCDESTROY:
        rune_cpu_pace_close(&w->cpu_pace);
        for (int i = 0; i < 2; ++i) {
            if (w->material_power[i]) UnregisterPowerSettingNotification(w->material_power[i]);
            w->material_power[i] = NULL;
        }
        rune_win_pointer_grab(w, 0);
        rune_win_raw_motion(w, 0);
        rune_ime_reset(&w->ime);
        rune_win_touchpad_close(w);
        rune_win_unfollow_settings(w->settings);
        w->settings = NULL;
        clear_input_frame(w);
        if (w->worker) {
            rune_wgl_worker_close(w->worker);
            w->worker = NULL;
        }
        if (w->redraw != redraw_system) RemovePropW(hwnd, RUNE_REDRAW_PROPERTY);
        if (w->overlay) RemovePropW(hwnd, L"RuneOverlayWindow");
        free(w->drag_hits);
        w->drag_hits = NULL;
        w->drag_count = 0;
        rune_lifecycle_destroy(hwnd, &w->lifecycle);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        w->hwnd = NULL;
        return DefWindowProcW(hwnd, msg, wp, lp);
    case WM_MOUSEACTIVATE: {
        w->pending_activation = 0;
        if (w->overlay ? !w->overlay_keys : w->no_activate) return MA_NOACTIVATE;
        LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
        if (result == MA_ACTIVATE && LOWORD(lp) == HTCLIENT) {
            w->pending_activation = down_family(HIWORD(lp));
        }
        return result;
    }
    case WM_NCLBUTTONDOWN: case WM_NCRBUTTONDOWN: case WM_NCMBUTTONDOWN: case WM_NCXBUTTONDOWN:
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_NONCLIENT_PRESS});
        break;
    case WM_NCHITTEST:
        if (w->overlay) {
            POINT p = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(hwnd, &p);
            return emit(w, (RuneWinEvent){.kind = RUNE_WIN_OVERLAY_HIT, .x = p.x, .y = p.y}) ? HTCLIENT : HTTRANSPARENT;
        }
        if (w->drag_count && !rune_custom_frame_installed(hwnd)) {
            LRESULT hit = DefWindowProcW(hwnd, msg, wp, lp);
            POINT p = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            if (hit != HTCLIENT || !ScreenToClient(hwnd, &p)) return hit;
            return rune_win_drag_hit(hwnd, p.x, p.y);
        }
        break;
    case rune_cpu_pace_message:
        if (rune_cpu_pace_consume(&w->cpu_pace, wp) && w->running && tracks_cpu_paint(w))
            ask_resting_redraw(w, RUNE_WIN_DRAW_TIMER);
        return 0;
    case WM_APP + 0x7b5: {
        int outcome = rune_dxgi_ready(w->dxgi, wp);
        if (!outcome) return 0; // Stale tickets have no side effects.
        if (outcome == 2) emit(w, (RuneWinEvent){.kind = RUNE_WIN_SLOT_TIMEOUT});
        if (!w->running) return 0;
        // The fifth timeout after paying all earlier fallback presents means the
        // current swap chain lost its final release. Rebind on the next acquire.
        if (outcome == 6) rune_win_invalidate_visual(w, 0);
        if ((outcome == 1 || outcome == 5) && w->slot_timer && !w->input_frame_pending)
            ask_resting_redraw(w, RUNE_WIN_DRAW_TIMER);
        else
            ask_redraw(w);
        return 0;
    }
    case overlay_message:
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_OVERLAY_POINTER});
        return 0;
    case WM_NCCALCSIZE:
        if (wp && rune_win_preserve_client(hwnd) && !rune_custom_frame_installed(hwnd)) {
            NCCALCSIZE_PARAMS *params = (NCCALCSIZE_PARAMS *)lp;
            RECT previous = params->rgrc[2];
            DefWindowProcW(hwnd, msg, wp, lp);
            return rune_win_valid_rects(params, previous);
        }
        break;
    case WM_SIZING: {
        // This WndProc owns both the client frame and its size constraints.
        // Pull the current frame delta on every drag, including after a DPI
        // or custom titlebar change. Ignore unrelated native size proposals.
        if (!w->adjust_sizing || !lp || wp < WMSZ_LEFT || wp > WMSZ_BOTTOMRIGHT ||
            w->fullscreen || IsZoomed(hwnd)) break;
        RECT outer, client;
        if (!GetWindowRect(hwnd, &outer) || !GetClientRect(hwnd, &client)) break;
        int32_t dx = max(0, (outer.right - outer.left) - (client.right - client.left));
        int32_t dy = max(0, (outer.bottom - outer.top) - (client.bottom - client.top));
        MINMAXINFO limits = {0};
        SendMessageW(hwnd, WM_GETMINMAXINFO, 0, (LPARAM)&limits);
        if (!w->adjust_sizing) break;
        POINT lower = limits.ptMinTrackSize, upper = limits.ptMaxTrackSize;
        RECT proposed = *(const RECT *)lp;
        int32_t edges[4] = {proposed.left, proposed.top, proposed.right, proposed.bottom};
        w->adjust_sizing(edges, (uint32_t)wp, dx, dy, w->aspect_width, w->aspect_height,
                         max(1, lower.x - dx), max(1, lower.y - dy),
                         upper.x > 0 ? max(1, upper.x - dx) : 0, upper.y > 0 ? max(1, upper.y - dy) : 0);
        *(RECT *)lp = (RECT){edges[0], edges[1], edges[2], edges[3]};
        return TRUE;
    }
    case WM_GETMINMAXINFO: {
        if (w->fullscreen || !lp) break;
        RECT rect = client_to_window(hwnd, w->min_width, w->min_height, dpi_for(hwnd));
        MINMAXINFO *info = (MINMAXINFO *)lp;
        if (w->min_width > 0) info->ptMinTrackSize.x = rect.right - rect.left;
        if (w->min_height > 0) info->ptMinTrackSize.y = rect.bottom - rect.top;
        if (w->max_width > 0 || w->max_height > 0) {
            RECT maximum = client_to_window(hwnd, w->max_width, w->max_height, dpi_for(hwnd));
            if (w->max_width > 0) info->ptMaxTrackSize.x = maximum.right - maximum.left;
            if (w->max_height > 0) info->ptMaxTrackSize.y = maximum.bottom - maximum.top;
        }
        return 0;
    }
    case WM_DISPLAYCHANGE:
        w->refresh_expires = 0;
        w->last_monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_DISPLAY_CHANGE});
        ask_redraw(w);
        break;
    case WM_DPICHANGED: {
        w->refresh_expires = 0;
        w->last_monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        const RECT *r = (const RECT *)lp;
        SetWindowPos(hwnd, NULL, r->left, r->top, r->right-r->left, r->bottom-r->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
        resize_event(w);
        position_event(w);
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_DISPLAY_CHANGE});
        ask_redraw(w);
        return 0;
    }
    case WM_MOVE: {
        refresh_pointer_clip(w);
        HMONITOR current_monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        if (current_monitor) {
            if (w->last_monitor && current_monitor != w->last_monitor) {
                w->last_monitor = current_monitor;
                w->refresh_expires = 0;
                emit(w, (RuneWinEvent){.kind = RUNE_WIN_DISPLAY_CHANGE});
                ask_redraw(w);
            } else {
                w->last_monitor = current_monitor;
            }
        }
        position_event(w);
        if (!w->overlay) ask_redraw(w);
        break;
    }
    case WM_SYSCOMMAND:
        if (w->resize_sync && (wp & 0xfff0) == SC_SIZE) {
            // DefWindowProc runs the modal loop synchronously, including
            // WM_ENTERSIZEMOVE. A nested command restores its outer state.
            int outer = w->sizing_command;
            w->sizing_command = 1;
            LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
            if ((RuneWinWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA) == w) w->sizing_command = outer;
            return result;
        }
        break;
    case WM_ENTERSIZEMOVE:
        w->in_size_move = 1;
        if (w->resize_sync || w->redraw != redraw_system) {
            RECT client = {0};
            GetClientRect(hwnd, &client);
            int pending = w->redraw == redraw_wants || w->redraw == redraw_again || w->redraw == redraw_asked;
            if (emit(w, (RuneWinEvent){.kind = RUNE_WIN_RESIZE_ENTER, .value = w->sizing_command,
                                        .count = pending, .x = client.right, .y = client.bottom}))
                KillTimer(hwnd, frame_timer);
            if (rune_win_preserve_client(hwnd)) {
                ask_redraw(w);
                if (painting_window != w) UpdateWindow(hwnd);
            }
        }
        break;
    case WM_EXITSIZEMOVE:
        w->in_size_move = 0;
        if (w->resize_sync || w->redraw != redraw_system || (w->overlay && !w->popup)) {
            int delay = emit(w, (RuneWinEvent){.kind = RUNE_WIN_RESIZE_EXIT});
            if (delay < 0) ask_redraw(w);
            else if (delay > 0) SetTimer(hwnd, frame_timer, (UINT)delay, NULL);
        }
        break;
    case WM_SIZE:
        refresh_pointer_clip(w);
        if (w->touchpad) rune_touchpad_resize(w->touchpad);
        resize_event(w);
        visibility(w, hwnd);
        ask_redraw(w);
        // Paint inside the system's modal sizing loop so it can display the
        // new client area with its new pixels when this message returns.
        if (w->in_size_move && wp != SIZE_MINIMIZED && painting_window != w) UpdateWindow(hwnd);
        return 0;
    case WM_WINDOWPOSCHANGED: {
        w->refresh_expires = 0;
        LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
        visibility(w, hwnd);
        return result;
    }
    case WM_SETCURSOR:
        if (LOWORD(lp) == HTCLIENT) {
            SetCursor(w->cursor);
            return TRUE;
        }
        break;
    case WM_ERASEBKGND: return 1;
    case WM_PRINTCLIENT:
        if (w->cpu_first && !w->overlay && !w->handed && rune_win_dib_paint(&w->dib, (HDC)wp, NULL)) return 0;
        break;
    case RUNE_WIN_DIB_RETRY_MESSAGE:
        if (tracks_cpu_paint(w) && rune_win_dib_collect(&w->dib)) ask_redraw(w);
        return 0;
    case WM_PAINT: {
        BOOL tracked = tracks_cpu_paint(w);
        uint64_t generation = w->dib.generation;
        BOOL retry_owed = tracked && w->dib.retry_full;
        if (tracked) rune_paint_step(&w->paint_wake, RunePaintBeginWM, GetUpdateRect(hwnd, NULL, FALSE));
        PAINTSTRUCT paint = {0};
        HDC paint_dc = BeginPaint(hwnd, &paint);
        if (tracked && !IsRectEmpty(&paint.rcPaint)) {
            w->paint_wake.exposed = 1;
            if (!w->dispatch || !w->running) rune_win_dib_paint(&w->dib, paint_dc, &paint.rcPaint);
        }
        // Keep the paint region alive until the copy-model Present returns.
        // Nested paints and ordinary flip-model frames validate immediately.
        BOOL sync_paint = w->redraw != redraw_painting && w->redraw != redraw_again &&
                          w->dispatch && w->running && IsWindowVisible(hwnd) && !IsIconic(hwnd) &&
                          rune_win_preserve_client(hwnd);
        if (!sync_paint) EndPaint(hwnd, &paint);
        if (w->redraw == redraw_painting || w->redraw == redraw_again) {
            w->redraw = redraw_again;
            if (tracked) {
                rune_paint_step(&w->paint_wake, RunePaintRequest, 0);
                finish_internal_paint(w);
            }
            return 0;
        }
        int reason = w->redraw == redraw_asked ? w->redraw_reason : 0;
        if (tracked && (w->paint_wake.exposed || w->dib.retry_full)) reason = 0;
        w->redraw_reason = 0;
        if (w->redraw != redraw_system) w->redraw = redraw_idle;
        if (!sync_paint && w->defer_startup_hooks && (!IsWindowVisible(hwnd) || IsIconic(hwnd))) {
            if (!w->lifecycle.presented && w->running && KillTimer(hwnd, ready_timer))
                emit(w, (RuneWinEvent){.kind = RUNE_WIN_READY_WITHOUT_FRAME});
            if (tracked) finish_internal_paint(w);
            return 0;
        }
        if (sync_paint || (w->dispatch && w->running && !IsIconic(hwnd))) {
            KillTimer(hwnd, frame_timer);
            rune_cpu_pace_disarm(&w->cpu_pace);
            KillTimer(hwnd, rest_wake_timer);
            // Modal UI can synchronously repaint a sibling during a frame callback.
            RuneWinWindow *outer = painting_window;
            int restore_gl = outer && outer->gl;
            HDC previous_dc = restore_gl ? rune_lazy_wglGetCurrentDC() : NULL;
            HGLRC previous_gl = restore_gl ? rune_lazy_wglGetCurrentContext() : NULL;
            painting_window = w;
            if (w->redraw != redraw_system) w->redraw = redraw_painting;
            if (!w->context_released && (!w->cpu_first || w->handed) && !rune_win_make_current(w))
                context_activation_failed(w);
            uint64_t outer_input = w->painting_input_generation;
            w->painting_input_generation = w->input_generation;
            int lost = w->pending_context_loss;
            w->pending_context_loss = 0;
            int outer_timer = w->painting_timer;
            w->painting_timer = reason == RUNE_WIN_DRAW_TIMER;
            int next = w->context_failed ? -2 : emit(w, (RuneWinEvent){
                .kind = RUNE_WIN_FRAME, .value = reason, .gpu_lost = lost
            });
            w->painting_timer = outer_timer;
            if (sync_paint) EndPaint(hwnd, &paint);
            // A quiet frame or a pending GPU may leave the CPU painter idle.
            // BeginPaint has validated the OS-owned expose by now, so repair
            // it from the retained front image when no submit consumed it.
            if (tracked && (w->paint_wake.exposed || retry_owed) && tracks_cpu_paint(w) &&
                w->dib.generation == generation && w->dib.dc && IsWindowVisible(hwnd) && !IsIconic(hwnd)) {
                RECT client;
                if (GetClientRect(hwnd, &client) && client.right == w->dib.width &&
                    client.bottom == w->dib.height && dpi_for(hwnd) == w->dib_dpi) {
                    HDC destination = GetDC(hwnd);
                    BOOL copied = rune_win_dib_replay(&w->dib, destination);
                    if (destination) ReleaseDC(hwnd, destination);
                    if (copied) {
                        rune_paint_step(&w->paint_wake, RunePaintAcknowledge, 0);
                        if (rune_win_cpu_uncovered(w))
                            emit(w, (RuneWinEvent){.kind = RUNE_WIN_CPU_REPLAY});
                    }
                    else { w->dib.retry_full = TRUE; ask_redraw(w); }
                }
            }
            w->painting_input_generation = outer_input;
            painting_window = outer;
            if (restore_gl && (rune_lazy_wglGetCurrentContext() != previous_gl || rune_lazy_wglGetCurrentDC() != previous_dc) &&
                !rune_lazy_wglMakeCurrent(previous_dc, previous_gl)) {
                rune_lazy_wglMakeCurrent(NULL, NULL);
                context_activation_failed(outer);
            }
            if (w->context_failed || next == -2) {
                w->running = 0;
                PostMessageW(hwnd, WM_NULL, 0, 0);
            } else if (next == RUNE_WIN_CONTINUE_MOTION) {
                if (w->in_size_move) {
                    SetTimer(hwnd, frame_timer, 8, NULL);
                } else if (w->dxgi && (!w->cpu_first || w->handed)) {
                    if (rune_dxgi_arm_next(w->dxgi)) ask_redraw(w);
                } else if (rune_win_present_paced(w)) {
                    ask_redraw(w);
                } else {
                    SetTimer(hwnd, frame_timer, 16, NULL);
                }
            } else if (next >= 0) {
                SetTimer(hwnd, frame_timer, (UINT)next, NULL);
            }
            if (w->redraw == redraw_again) {
                w->redraw = redraw_wants;
                // The outer pump cannot flush a redraw queued by a frame
                // callback until DefWindowProc leaves the modal loop.
                if (w->in_size_move && w->running) ask_redraw(w);
            }
            else if (w->redraw == redraw_painting) w->redraw = redraw_idle;
        }
        if (tracked) finish_internal_paint(w);
        return 0;
    }
    case WM_TIMER:
        if (wp == modal_timer) {
            if (!w->in_size_move || !w->running) KillTimer(hwnd, modal_timer);
            else if (emit(w, (RuneWinEvent){.kind = RUNE_WIN_MODAL_TICK})) ask_resting_redraw(w, RUNE_WIN_DRAW_TIMER);
            return 0;
        }
        if (wp == resize_timer) {
            KillTimer(hwnd, resize_timer);
            if (w->running && emit(w, (RuneWinEvent){.kind = RUNE_WIN_RESIZE_TIMER})) ask_redraw(w);
            return 0;
        }
        if (wp == ready_timer) {
            KillTimer(hwnd, ready_timer);
            if (w->running && !w->lifecycle.presented)
                emit(w, (RuneWinEvent){.kind = RUNE_WIN_READY_WITHOUT_FRAME});
            return 0;
        }
        if (wp == overlay_timer) {
            KillTimer(hwnd, overlay_timer);
            emit(w, (RuneWinEvent){.kind = RUNE_WIN_OVERLAY_DUE});
            return 0;
        }
        if (wp == rest_wake_timer) {
            if (KillTimer(hwnd, rest_wake_timer) && w->running) {
                if (!IsIconic(hwnd) && IsWindowVisible(hwnd))
                    ask_resting_redraw(w, RUNE_WIN_DRAW_TIMER);
                else
                    emit(w, (RuneWinEvent){.kind = RUNE_WIN_REST_WAKE});
            }
            return 0;
        }
        if (wp == rest_timer) {
            KillTimer(hwnd, rest_timer);
            emit(w, (RuneWinEvent){.kind = RUNE_WIN_REST_TIMER});
            return 0;
        }
        if (wp == presentation_timer) {
            KillTimer(hwnd, presentation_timer);
            emit(w, (RuneWinEvent){.kind = RUNE_WIN_PRESENTATION_TIMER});
            return 0;
        }
        if (wp == rune_cloak_timer) {
            ULONGLONG now = GetTickCount64();
            if (w->lifecycle.cloaked && (now >= w->lifecycle.deadline ||
                !SetTimer(hwnd, rune_cloak_timer, (UINT)(w->lifecycle.deadline - now), NULL))) {
                rune_lifecycle_lift(hwnd, &w->lifecycle, TRUE);
            }
            return 0;
        }
        if (wp != frame_timer) break;
        KillTimer(hwnd, frame_timer);
        ask_resting_redraw(w, RUNE_WIN_DRAW_TIMER);
        return 0;
    case wake_message:
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_WAKE});
        if (!IsIconic(hwnd) && IsWindowVisible(hwnd)) ask_resting_redraw(w, RUNE_WIN_DRAW_APP);
        return 0;
    case WM_CLOSE:
        // Our posted close uses WPARAM=1 to bypass only the user's veto hook.
        if (!w->dispatch || emit(w, (RuneWinEvent){.kind = RUNE_WIN_CLOSE, .value = wp == 1 ? 0 : 1})) {
            w->running = 0;
            PostMessageW(hwnd, WM_NULL, 0, 0);
        } else {
            ask_redraw(w);
        }
        return 0;
    case WM_DWMCOMPOSITIONCHANGED:
    case WM_SETTINGCHANGE: case WM_SYSCOLORCHANGE: case WM_THEMECHANGED: case WM_DWMCOLORIZATIONCOLORCHANGED: {
        if (msg == WM_SETTINGCHANGE) w->wheel_cached = 0;
        const wchar_t *area = (msg == WM_SETTINGCHANGE) ? (const wchar_t *)lp : NULL;
        uint32_t length = area ? (uint32_t)wcsnlen(area, 256) : 0;
        RuneWinMenuQueryScope query = msg == WM_SETTINGCHANGE ? w->menu_query : NULL;
        int scoped = query && query(1, (const uint16_t *)area, length);
        BOOL tablet = area && (!_wcsicmp(area, L"ConvertibleSlateMode") || !_wcsicmp(area, L"UserInteractionMode"));
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_SETTINGS, .value = tablet,
            .text = (const uint16_t *)area, .length = length});
        ask_redraw(w);
        if (scoped) {
            LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
            query(0, NULL, 0);
            return result;
        }
        break;
    }
    case WM_INPUT:
        receive_raw_mouse(w, lp);
        return DefWindowProcW(hwnd, msg, wp, lp);
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
        w->ime.placed = FALSE;
        if (msg == WM_KILLFOCUS) {
            rune_win_pointer_grab(w, 0);
            rune_win_raw_motion(w, 0);
            rune_ime_reset(&w->ime);
            w->ime.owner = 0;
            w->pending_activation = 0;
            cancel_contacts(w);
        }
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_FOCUS, .value = msg == WM_SETFOCUS});
        ask_redraw(w);
        break;
    case DM_POINTERHITTEST:
        if (w->touchpad && rune_touchpad_contact(w->touchpad, GET_POINTERID_WPARAM(wp))) return 0;
        break;
    case WM_POINTERENTER: case WM_POINTERDOWN: case WM_POINTERUPDATE: case WM_POINTERUP:
    case WM_POINTERLEAVE: case WM_POINTERCAPTURECHANGED:
        if ((!w->overlay || w->popup) && contact_message(w, msg, wp, lp)) return 0;
        break;
    case WM_MOUSEMOVE: {
        if (suppress_contact_mouse(w)) return 0;
        if (!w->tracking_mouse) {
            TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, hwnd, 0};
            w->tracking_mouse = TrackMouseEvent(&track);
        }
        BOOL pending = w->input_frame_pending;
        uint64_t generation = w->input_generation;
        int dirty = emit(w, (RuneWinEvent){.kind = RUNE_WIN_MOVE, .x = GET_X_LPARAM(lp), .y = GET_Y_LPARAM(lp), .mods = modifiers()});
        if (dirty == RUNE_WIN_SKIP_POINTER_REDRAW) {
            // An inert move must not block startup work waiting on a frame
            // which will never be requested. Keep earlier and nested input.
            if (w->input_generation == generation + 1) {
                w->input_generation = generation;
                if (!pending) clear_input_frame(w);
            }
        } else if (!w->overlay || dirty) ask_redraw(w);
        return 0;
    }
    case WM_MOUSELEAVE:
        w->tracking_mouse = 0;
        if (suppress_contact_mouse(w)) return 0;
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_LEAVE});
        ask_redraw(w);
        return 0;
    case WM_LBUTTONDOWN: case WM_LBUTTONUP: case WM_LBUTTONDBLCLK:
    case WM_RBUTTONDOWN: case WM_RBUTTONUP: case WM_RBUTTONDBLCLK:
    case WM_MBUTTONDOWN: case WM_MBUTTONUP: case WM_MBUTTONDBLCLK:
    case WM_XBUTTONDOWN: case WM_XBUTTONUP: case WM_XBUTTONDBLCLK: {
        int family = down_family(msg);
        int activating = family != 0 && w->pending_activation == family;
        if (family) w->pending_activation = 0;
        if (suppress_contact_mouse(w)) return msg >= WM_XBUTTONDOWN ? TRUE : 0;
        int down = msg != WM_LBUTTONUP && msg != WM_RBUTTONUP && msg != WM_MBUTTONUP && msg != WM_XBUTTONUP;
        int extra = msg >= WM_XBUTTONDOWN;
        uint32_t button;
        if (extra) button = GET_XBUTTON_WPARAM(wp) == XBUTTON1 ? 3 : 4;
        else if (msg >= WM_MBUTTONDOWN) button = 2;
        else if (msg >= WM_RBUTTONDOWN) button = 1;
        else button = 0;
        if (down) {
            if (w->overlay ? w->overlay_keys : !w->no_activate) SetFocus(hwnd);
            SetCapture(hwnd);
            w->buttons |= 1 << button;
        }
        emit(w, (RuneWinEvent){.kind = down ? RUNE_WIN_DOWN : RUNE_WIN_UP, .value = button, .activating = activating,
                               .x = GET_X_LPARAM(lp), .y = GET_Y_LPARAM(lp), .mods = modifiers()});
        if (!down) {
            w->buttons &= ~(1 << button);
            if (!w->buttons && GetCapture() == hwnd) ReleaseCapture();
        }
        ask_redraw(w);
        return extra ? TRUE : 0;
    }
    case WM_CAPTURECHANGED: case WM_CANCELMODE:
        if (msg == WM_CANCELMODE) cancel_contacts(w);
        if (w->buttons) {
            w->buttons = 0;
            emit(w, (RuneWinEvent){.kind = RUNE_WIN_CAPTURE_LOST});
            ask_redraw(w);
        }
        break;
    case WM_MOUSEWHEEL: case WM_MOUSEHWHEEL: {
        POINT p = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        ScreenToClient(hwnd, &p);
        int horizontal = msg == WM_MOUSEHWHEEL;
        if (!w->wheel_cached) {
            UINT lines = 3, chars = 1;
            SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
            SystemParametersInfoW(SPI_GETWHEELSCROLLCHARS, 0, &chars, 0);
            w->wheel_lines = lines;
            w->wheel_chars = chars;
            w->wheel_cached = 1;
        }
        UINT count = horizontal ? w->wheel_chars : w->wheel_lines;
        float ticks = (float)GET_WHEEL_DELTA_WPARAM(wp) / WHEEL_DELTA;
        emit(w, (RuneWinEvent){.kind = RUNE_WIN_WHEEL, .x = p.x, .y = p.y, .horizontal = horizontal,
                               .ticks = horizontal ? -ticks : ticks, .count = count, .mods = modifiers()});
        ask_redraw(w);
        return 0;
    }
    case WM_KEYDOWN: case WM_SYSKEYDOWN: case WM_KEYUP: case WM_SYSKEYUP: {
        int down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
        UINT scan = (lp >> 16) & 0xff;
        UINT extended = (lp >> 24) & 1;
        UINT vk = (UINT)wp;
        if (vk == VK_SHIFT) vk = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
        if (vk == VK_CONTROL) vk = extended ? VK_RCONTROL : VK_LCONTROL;
        if (vk == VK_MENU) vk = extended ? VK_RMENU : VK_LMENU;
        HKL layout = GetKeyboardLayout(0);
        uint32_t mods = modifiers();
        uint32_t shortcut = down && vk != VK_PACKET ? shortcut_character(vk, scan, layout, &mods) : 0;
        int taken = emit(w, (RuneWinEvent){.kind = down ? RUNE_WIN_KEY_DOWN : RUNE_WIN_KEY_UP,
                          .value = vk, .scan = scan | (extended << 8), .mods = mods,
                          .system_key = msg == WM_SYSKEYDOWN || msg == WM_SYSKEYUP,
                          .layout_char = MapVirtualKeyExW(vk, MAPVK_VK_TO_CHAR, layout),
                          .shortcut_char = shortcut,
                          .repeated = down && (((uintptr_t)lp >> 30) & 1)});
        ask_redraw(w);
        if (taken) {
            if (down) w->translated_key = 1;
            return 0;
        }
        break;
    }
    case WM_CHAR:
    case WM_SYSCHAR: {
        int taken = emit(w, (RuneWinEvent){.kind = RUNE_WIN_CHAR, .value = (uint16_t)wp,
                         .scan = ((uintptr_t)lp >> 16) & 0x1ff, .mods = modifiers(),
                         .repeated = (int)(((uintptr_t)lp >> 30) & 1)});
        ask_redraw(w);
        if (taken || msg == WM_CHAR) return 0;
        break;
    }
    case WM_INPUTLANGCHANGE:
        w->ime.layout = NULL;
        if (!w->ime.hasArea) {
            HKL layout = (HKL)lp;
            if (layout_requires_ime(layout)) {
                if (ImmAssociateContextEx(hwnd, NULL, IACE_CHILDREN)) w->ime.associated = FALSE;
                w->ime.detached = TRUE;
            }
            ask_redraw(w);
        }
        break;
    case WM_IME_SETCONTEXT:
        // Candidate UI remains enabled while parked. Switching to an editable
        // field may reuse the same association and never send this message again.
        lp = (LPARAM)rune_ime_context_mask((uintptr_t)lp);
        break;
    case WM_IME_REQUEST: {
        LRESULT answer;
        if (rune_ime_request(&w->ime, hwnd, wp, lp, &answer)) return answer;
        break;
    }
    case WM_IME_NOTIFY:
        if (rune_ime_suppress(msg, (uint32_t)wp, w->ime.hasArea)) return 0;
        if (!w->ime.changing) rune_ime_notify(&w->ime, hwnd, wp, lp);
        break;
    case WM_IME_STARTCOMPOSITION:
        if (rune_ime_suppress(msg, (uint32_t)wp, w->ime.hasArea)) {
            cancel_focused_composition(hwnd);
            return 0;
        }
        if (w->ime.enabled && !w->ime.changing) {
            w->ime.ended = FALSE;
            w->ime.placed = FALSE;
            if (emit(w, (RuneWinEvent){.kind = RUNE_WIN_IME_ENABLED})) ask_redraw(w);
        }
        break;
    case WM_IME_COMPOSITION:
        if (rune_ime_suppress(msg, (uint32_t)wp, w->ime.hasArea)) return 0;
        if (w->ime.enabled) {
            if (rune_ime_compose(&w->ime, hwnd, w, emit, lp)) ask_redraw(w);
            return 0;
        }
        break;
    case WM_IME_ENDCOMPOSITION: {
        w->ime.lists = 0;
        w->ime.placed = FALSE;
        if (w->ime.changing || !w->ime.enabled) break;
        // Hangul input can send its result after END. Collect the final
        // result now and suppress a second commit until the next START.
        BOOL redraw = w->ime.composing && rune_ime_compose(&w->ime, hwnd, w, emit, GCS_RESULTSTR);
        w->ime.composing = FALSE;
        w->ime.ended = TRUE;
        if (emit(w, (RuneWinEvent){.kind = RUNE_WIN_IME_DISABLED}) || redraw) ask_redraw(w);
        break;
    }
    case WM_DROPFILES: {
        POINT p = {0};
        HDROP drop = (HDROP)wp;
        DragQueryPoint(drop, &p);
        rune_win_drop_event(w, RUNE_WIN_DROP_END, drop, p.x, p.y);
        DragFinish(drop);
        return 0;
    }
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

void *rune_win_gl_proc(const char *name) {
    if (!name) return NULL;
    PROC p = rune_lazy_wglGetProcAddress(name);
    if (!p || (uintptr_t)p <= 3 || (uintptr_t)p == UINTPTR_MAX)
        p = rune_win_system_gl_export(name);
    return (void *)p;
}

const char *rune_win_current_gl_renderer(void) {
    typedef const unsigned char *(WINAPI *RuneGLGetString)(unsigned int);
    RuneGLGetString getString = (RuneGLGetString)rune_win_gl_proc("glGetString");
    return getString ? (const char *)getString(0x1F01 /* GL_RENDERER */) : NULL;
}

static RuneWinWindow *create_window(const uint16_t *title, int32_t width, int32_t height,
                                    int32_t min_width, int32_t min_height, int32_t dark,
                                    char *error, int32_t error_capacity, int cpu_first) {
    double start = rune_win_boot_clock();
    RuneWinWindow *w = calloc(1, sizeof(*w));
    const char *failed = "window allocation";
    DPI_AWARENESS_CONTEXT previous_dpi = NULL;
    if (!w) goto fail;
    w->cpu_first = cpu_first;
    w->vsync_requested = 1;
    if (!taskbar_created) taskbar_created = RegisterWindowMessageW(L"TaskbarButtonCreated");
    if (!explorer_restarted) explorer_restarted = RegisterWindowMessageW(L"TaskbarCreated");
    w->min_width = min_width;
    w->min_height = min_height;
    previous_dpi = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    // The WGL context holds its GetDC handle until teardown. A common DC also
    // permits WS_EX_LAYERED when this window later needs to pass pointer input through.
    WNDCLASSEXW cls = {.cbSize = sizeof(cls), .style = CS_HREDRAW | CS_VREDRAW,
        .lpfnWndProc = window_proc, .hInstance = GetModuleHandleW(NULL),
        .hCursor = LoadCursorW(NULL, IDC_ARROW), .lpszClassName = class_name};
    if (!RegisterClassExW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        failed = "RegisterClassExW";
        goto fail;
    }
    UINT dpi = GetDpiForSystem();
    RECT rect = client_to_window(w->hwnd, width, height, dpi);
    if (!CreateWindowExW(0, class_name, (const wchar_t *)title, WS_OVERLAPPEDWINDOW,
            CW_USEDEFAULT, CW_USEDEFAULT, rect.right-rect.left, rect.bottom-rect.top,
            NULL, NULL, cls.hInstance, w)) {
        failed = "CreateWindowExW";
        goto fail;
    }
    w->settings = rune_win_follow_settings(w->hwnd);
    if (dpi_for(w->hwnd) != dpi) {
        rect = client_to_window(w->hwnd, width, height, dpi_for(w->hwnd));
        SetWindowPos(w->hwnd, NULL, 0, 0, rect.right-rect.left, rect.bottom-rect.top,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    w->cursor = LoadCursorW(NULL, IDC_ARROW);
    w->ime.enabled = w->ime.associated = TRUE;
    rune_win_dark_title(w, dark);
    DragAcceptFiles(w->hwnd, TRUE);
    rune_win_boot_end("native_window", start);
    if (cpu_first) failed = NULL;
    else {
        w->dc = GetDC(w->hwnd);
        failed = w->dc ? rune_wgl_configure(w->dc, &w->gl, &w->vsync) : "GetDC";
    }
    if (!failed) {
        if (previous_dpi) SetThreadDpiAwarenessContext(previous_dpi);
        return w;
    }
fail:
    if (error && error_capacity > 0)
        snprintf(error, (size_t)error_capacity, "%s failed (Win32 error %lu)", failed, (unsigned long)GetLastError());
    rune_win_destroy(w);
    if (previous_dpi) SetThreadDpiAwarenessContext(previous_dpi);
    return NULL;
}

RuneWinWindow *rune_win_create(const uint16_t *title, int32_t width, int32_t height,
                               int32_t min_width, int32_t min_height, int32_t dark,
                               char *error, int32_t error_capacity) {
    return create_window(title, width, height, min_width, min_height, dark, error, error_capacity, 0);
}

RuneWinWindow *rune_win_create_cpu(const uint16_t *title, int32_t width, int32_t height,
                                   int32_t min_width, int32_t min_height, int32_t dark,
                                   char *error, int32_t error_capacity) {
    return create_window(title, width, height, min_width, min_height, dark, error, error_capacity, 1);
}

void rune_win_gpu_start(RuneWinWindow *w, int32_t urgent, void *context,
                        RuneWinGPUPrepare prepare, RuneWinGPURelease release) {
    if (!w || !w->hwnd || !w->cpu_first || w->worker || w->gl || w->gpu_failed) {
        if (release) release(context);
        return;
    }
    w->worker = rune_wgl_worker_start(w->hwnd, gpu_ready_message, urgent, context, prepare, release);
    w->gpu_failed = !w->worker;
    if (w->gpu_failed) ask_redraw(w);
}

void rune_win_gpu_raise(RuneWinWindow *w) {
    if (w && w->worker) rune_wgl_worker_raise(w->worker);
}

int32_t rune_win_gpu_state(RuneWinWindow *w) {
    if (!w || w->gpu_failed) return -1;
    return w->gl ? 1 : w->worker ? rune_wgl_worker_state(w->worker) : 0;
}

static LRESULT CALLBACK visual_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCHITTEST) return HTTRANSPARENT;
    if (msg == WM_ERASEBKGND) return 1;
    if (msg == WM_PAINT) {
        PAINTSTRUCT paint;
        BeginPaint(hwnd, &paint);
        EndPaint(hwnd, &paint);
        if (!IsRectEmpty(&paint.rcPaint)) PostMessageW(GetParent(hwnd), rune_request_paint, 0, 0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static HWND make_gl_visual(HWND owner) {
    static const wchar_t name[] = L"RuneSwiftWGLVisual";
    WNDCLASSW cls = {.style = CS_OWNDC, .lpfnWndProc = visual_proc,
                     .hInstance = GetModuleHandleW(NULL), .lpszClassName = name};
    if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
    return CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_NOPARENTNOTIFY, name, L"",
                           WS_CHILD | WS_DISABLED | WS_CLIPSIBLINGS, 0, 0, 1, 1,
                           owner, NULL, cls.hInstance, NULL);
}

int32_t rune_win_make_current(RuneWinWindow *w) {
    if (w->gl) return rune_lazy_wglGetCurrentContext() == w->gl || rune_lazy_wglMakeCurrent(w->dc, w->gl);
    if (!w->worker || rune_win_gpu_state(w) != 1) return 0;
    // The GDI parent's pixel format never changes. The worker's GL context moves
    // to a private DC on the same adapter and with the same pixel format.
    w->gl_child = make_gl_visual(w->hwnd);
    if (!w->gl_child || !(w->dc = GetDC(w->gl_child)) ||
        !rune_wgl_worker_adopt(w->worker, w->dc, &w->gl)) {
        w->gpu_failed = 1;
        return 0;
    }
    w->vsync = rune_wgl_swap_interval(w->vsync_requested) && w->vsync_requested;
    rune_wgl_worker_close(w->worker);
    w->worker = NULL;
    return 1;
}

int32_t rune_win_has_redraw(const RuneWinWindow *w) {
    return w->redraw != redraw_idle && w->redraw != redraw_system;
}

// An out-of-frame timer must not overwrite the ordinary paint timer, which
// can be waiting for a resize, slot, presentation or device recovery.
void rune_win_rest_wake(RuneWinWindow *w, int32_t delay_ms) {
    if (delay_ms < 0) KillTimer(w->hwnd, rest_wake_timer);
    else SetTimer(w->hwnd, rest_wake_timer, (UINT)delay_ms, NULL);
}

void rune_win_rest_timer(RuneWinWindow *w, int32_t delay_ms) {
    if (delay_ms < 0) KillTimer(w->hwnd, rest_timer);
    else SetTimer(w->hwnd, rest_timer, (UINT)delay_ms, NULL);
}

void rune_win_presentation_timer(RuneWinWindow *w, int32_t delay_ms) {
    if (delay_ms < 0) KillTimer(w->hwnd, presentation_timer);
    else SetTimer(w->hwnd, presentation_timer, (UINT)delay_ms, NULL);
}
uint64_t rune_win_dxgi_epoch(RuneWinWindow *w) { return w->dxgi ? w->dxgi_epoch : 0; }
int32_t rune_win_present_count(RuneWinWindow *w, uint32_t *count) {
    return rune_dxgi_present_count(w->dxgi, count);
}
int32_t rune_win_frame_statistics(RuneWinWindow *w, RuneWinFrameStatistics *out) {
    return rune_dxgi_stats(w->dxgi, out);
}

void rune_win_trim_gpu(RuneWinWindow *w, int32_t all) {
    if (w->context_released || (w->cpu_first && !w->handed)) return;
    HGLRC previous = rune_lazy_wglGetCurrentContext();
    HDC previous_dc = rune_lazy_wglGetCurrentDC();
    if (!rune_win_make_current(w)) {
        context_activation_failed(w);
        return;
    }
    emit(w, (RuneWinEvent){.kind = RUNE_WIN_TRIM_GPU, .value = (uint32_t)all});
    if (previous != w->gl && !rune_lazy_wglMakeCurrent(previous_dc, previous)) {
        rune_lazy_wglMakeCurrent(NULL, NULL);
        if (painting_window) {
            context_activation_failed(painting_window);
        }
    }
}

int32_t rune_win_running(RuneWinWindow *w) { return w->context_failed ? -1 : w->running; }
uint32_t rune_win_thread(void) { return GetCurrentThreadId(); }
void rune_win_wake_thread(uint32_t thread) { PostThreadMessageW(thread, WM_NULL, 0, 0); }

int32_t rune_win_window_mode(RuneWinWindow *w) {
    return w && w->hwnd ? (w->fullscreen ? 1 : 0) | (IsZoomed(w->hwnd) ? 2 : 0) : 0;
}

void rune_win_toggle_fullscreen(RuneWinWindow *w) {
    HWND hwnd = w->hwnd;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(hwnd));
    DWORD style = (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE);
    DWORD ex = (DWORD)GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    const DWORD edges = WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE | WS_EX_CLIENTEDGE | WS_EX_STATICEDGE;
    UINT flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED;
    BOOL was_fullscreen = w->fullscreen;
    if (w->fullscreen) {
        if (style & WS_VISIBLE) rune_lifecycle_hold_transition(hwnd, &w->lifecycle, FALSE);
        w->fullscreen = 0;
        SetWindowLongPtrW(hwnd, GWL_STYLE, w->windowed_style | (style & WS_VISIBLE));
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex & ~edges) | w->windowed_edges);
        WINDOWPLACEMENT placement = w->windowed_placement;
        RECT r = w->windowed_rect;
        // Change the frame and the bounds together. Let Windows choose a valid
        // placement when the saved monitor has since been disconnected.
        if (placement.showCmd != SW_SHOWMAXIMIZED && placement.showCmd != SW_SHOWMINIMIZED &&
            r.right > r.left && r.bottom > r.top && MonitorFromRect(&r, MONITOR_DEFAULTTONULL)) {
            SetWindowPos(hwnd, NULL, r.left, r.top, r.right - r.left, r.bottom - r.top, flags);
        } else {
            if (!(style & WS_VISIBLE)) {
                if (placement.showCmd == SW_SHOWMAXIMIZED) w->maximize_on_show = 1;
                placement.showCmd = SW_HIDE;
            } else if (placement.showCmd == SW_HIDE) placement.showCmd = SW_SHOWNOACTIVATE;
            rune_restore_placement(hwnd, &placement);
            SetWindowPos(hwnd, NULL, 0, 0, 0, 0, flags | SWP_NOMOVE | SWP_NOSIZE);
        }
    } else {
        MONITORINFO monitor = {.cbSize = sizeof(monitor)};
        w->windowed_placement.length = sizeof(WINDOWPLACEMENT);
        if (GetWindowPlacement(hwnd, &w->windowed_placement) && GetWindowRect(hwnd, &w->windowed_rect) &&
            GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor)) {
            if (style & WS_VISIBLE) rune_lifecycle_hold_transition(hwnd, &w->lifecycle, FALSE);
            w->windowed_style = style & ~(WS_MAXIMIZE | WS_MINIMIZE | WS_VISIBLE);
            w->windowed_edges = ex & edges;
            w->fullscreen = 1;
            SetWindowLongPtrW(hwnd, GWL_STYLE, (style & ~(WS_OVERLAPPEDWINDOW | WS_MAXIMIZE | WS_MINIMIZE)) | WS_POPUP);
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex & ~edges);
            RECT *r = &monitor.rcMonitor;
            SetWindowPos(hwnd, NULL, r->left, r->top, r->right - r->left, r->bottom - r->top, flags);
        }
    }
    if (previous) SetThreadDpiAwarenessContext(previous);
    refresh_taskbar(w);
    if ((style & WS_VISIBLE) && was_fullscreen != w->fullscreen) ask_redraw(w);
}

static void restore_hidden_placement(RuneWinWindow *w) {
    // Clearing WS_MAXIMIZE alone would leave a hidden maximized HWND
    // with its monitor-sized bounds as its new restored frame.
    if (!IsWindowVisible(w->hwnd) && IsZoomed(w->hwnd)) {
        WINDOWPLACEMENT saved = {.length = sizeof(saved)};
        if (GetWindowPlacement(w->hwnd, &saved) && !IsRectEmpty(&saved.rcNormalPosition)) {
            saved.flags &= ~WPF_RESTORETOMAXIMIZED;
            saved.showCmd = SW_HIDE;
            SetWindowLongPtrW(w->hwnd, GWL_STYLE, GetWindowLongPtrW(w->hwnd, GWL_STYLE) & ~(LONG_PTR)WS_MAXIMIZE);
            SetWindowPlacement(w->hwnd, &saved);
        }
    }
}

void rune_win_configure(RuneWinWindow *w, RuneWinOptions options) {
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    if (w->fullscreen) rune_win_toggle_fullscreen(w);
    restore_hidden_placement(w);
    RECT client, outer;
    GetClientRect(w->hwnd, &client);
    GetWindowRect(w->hwnd, &outer);
    w->max_width = options.max_width;
    w->max_height = options.max_height;
    DWORD style = options.borderless ? WS_POPUP : WS_OVERLAPPEDWINDOW;
    style |= GetWindowLongPtrW(w->hwnd, GWL_STYLE) & WS_VISIBLE;
    if (!options.resizable) style &= ~(WS_THICKFRAME | WS_MAXIMIZEBOX);
    if (!options.minimizable) style &= ~WS_MINIMIZEBOX;
    SetWindowLongPtrW(w->hwnd, GWL_STYLE, style);
    if (!options.closable) EnableMenuItem(GetSystemMenu(w->hwnd, FALSE), SC_CLOSE, MF_GRAYED | MF_BYCOMMAND);
    w->no_activate = options.no_activate;
    w->skip_taskbar = options.skip_taskbar;
    // Undo only the style bits owned by the previous configuration.
    LONG_PTR current = GetWindowLongPtrW(w->hwnd, GWL_EXSTYLE);
    LONG_PTR base = (current & ~w->added_window_styles) | w->removed_window_styles;
    LONG_PTR next = options.no_activate ? base | WS_EX_NOACTIVATE : base;
    if (options.tool_window) next = (next | WS_EX_TOOLWINDOW) & ~(LONG_PTR)WS_EX_APPWINDOW;
    w->added_window_styles = next & ~base;
    w->removed_window_styles = base & ~next;
    if (current != next) SetWindowLongPtrW(w->hwnd, GWL_EXSTYLE, next);
    if (options.capture_exclusion) rune_win_overlay_exclude(w, options.capture_exclusion > 0);
    // Preserve the requested client dimensions in the restored window placement.
    AdjustWindowRectExForDpi(&client, style, GetMenu(w->hwnd) != NULL,
                             (DWORD)GetWindowLongPtrW(w->hwnd, GWL_EXSTYLE), dpi_for(w->hwnd));
    rune_custom_frame_adjust(w->hwnd, &client, dpi_for(w->hwnd));
    outer.right = outer.left + client.right - client.left;
    outer.bottom = outer.top + client.bottom - client.top;
    SetWindowPos(w->hwnd, NULL, outer.left, outer.top, outer.right - outer.left, outer.bottom - outer.top,
                 SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    w->maximize_on_show = options.maximized && !options.fullscreen;
    if (options.fullscreen) rune_win_toggle_fullscreen(w);
    if (previous) SetThreadDpiAwarenessContext(previous);
}

// A hidden window defers the request until the first actual show. Replaying
// it after the user restores the window would maximize it on every show.
static void show_configured_window(RuneWinWindow *w, BOOL inactive) {
    if (!w->fullscreen && (w->maximize_on_show || IsZoomed(w->hwnd))) {
        w->maximize_on_show = 0;
        rune_show_maximized(w->hwnd, !inactive);
    } else if (w->fullscreen || !rune_restore_minimized(w->hwnd, !inactive)) {
        ShowWindow(w->hwnd, inactive ? SW_SHOWNOACTIVATE : SW_SHOW);
    }
    refresh_taskbar(w);
}

void rune_win_start(RuneWinWindow *w, void *context, RuneWinDispatch dispatch, int32_t inactive, int32_t visible) {
    w->context = context;
    w->dispatch = dispatch;
    w->running = 1;
    // A hidden or minimized window may receive no paint. Its app can still start
    // live work after one second. Only a successful presentation marks its handle ready.
    if (w->defer_startup_hooks && !SetTimer(w->hwnd, ready_timer, 1000, NULL))
        PostMessageW(w->hwnd, WM_TIMER, ready_timer, 0);
    resize_event(w);
    inactive = inactive || w->no_activate;
    if (visible && w->fullscreen) rune_lifecycle_hold_transition(w->hwnd, &w->lifecycle, !inactive);
    else if (visible) rune_lifecycle_hold(w->hwnd, &w->lifecycle, !inactive);
    position_event(w);
    if (visible) show_configured_window(w, inactive || w->lifecycle.cloaked);
    emit(w, (RuneWinEvent){.kind = RUNE_WIN_FOCUS, .value = GetFocus() == w->hwnd});
    UpdateWindow(w->hwnd);
}

int32_t rune_win_screen_reader(void) {
    BOOL active = FALSE;
    return SystemParametersInfoW(SPI_GETSCREENREADER, 0, &active, 0) && active;
}

int32_t rune_win_input_waiting(void) {
    MSG msg;
    const UINT flags = PM_NOREMOVE | PM_QS_INPUT | PM_QS_POSTMESSAGE;
    return PeekMessageW(&msg, NULL, WM_KEYFIRST, WM_KEYLAST, flags) ||
           PeekMessageW(&msg, NULL, WM_MOUSEFIRST, WM_MOUSELAST, flags);
}

int32_t rune_win_startup_may_run(int32_t dispatched_paint) {
    // An internal GDI paint or a frame waiting for a GPU slot need not have
    // a WM_PAINT available to peek. Wait for the window that took the input.
    if (input_windows_awaiting_frame || rune_win_input_waiting()) return 0;
    MSG msg;
    // A turn-end paint can precede the pump. Input dispatched after that paint
    // still gets its next requested frame before startup work.
    return dispatched_paint ||
           !PeekMessageW(&msg, NULL, WM_PAINT, WM_PAINT, PM_NOREMOVE | PM_QS_PAINT | PM_QS_POSTMESSAGE);
}

static _Thread_local int32_t last_turn_timer;
int32_t rune_win_turn_timer(void) { return last_turn_timer; }

int32_t rune_win_pump_turn(int32_t idle_work_owed, int32_t *painted) {
    drain_retired_popups();
    MSG msg;
    last_turn_timer = 0;
    if (painted) *painted = 0;
    if (idle_work_owed) {
        ++waiting_for_messages;
        BOOL received = PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE);
        --waiting_for_messages;
        if (!received) return RUNE_WIN_PUMP_IDLE;
        if (msg.message == WM_QUIT) return 0;
    } else {
        ++waiting_for_messages;
        int result = GetMessageW(&msg, NULL, 0, 0);
        --waiting_for_messages;
        if (result <= 0) return result;
    }
    last_turn_timer = msg.message == WM_TIMER;
    if (msg.hwnd && (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN) &&
        GetClassLongPtrW(msg.hwnd, GCLP_WNDPROC) == (ULONG_PTR)window_proc) {
        RuneWinWindow *w = (RuneWinWindow *)GetWindowLongPtrW(msg.hwnd, GWLP_USERDATA);
        if (w) {
            w->translated_key = 0;
            DispatchMessageW(&msg);
            if (!w->translated_key) TranslateMessage(&msg);
            return 1;
        }
    }
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
    if (painted && msg.message == WM_PAINT) *painted = 1;
    return 1;
}

int32_t rune_win_pump_or_idle(int32_t idle_work_owed) { return rune_win_pump_turn(idle_work_owed, NULL); }

int32_t rune_win_pump(void) { return rune_win_pump_or_idle(0); }

int32_t rune_win_run(RuneWinWindow *w, void *context, RuneWinDispatch dispatch, int32_t inactive) {
    rune_win_start(w, context, dispatch, inactive, 1);
    int result = 1;
    while (w->running && result > 0) result = rune_win_pump();
    w->dispatch = NULL;
    return result < 0 || w->context_failed ? -1 : 0;
}

void rune_win_request_close(RuneWinWindow *w) { PostMessageW(w->hwnd, WM_CLOSE, 1, 0); }
void rune_win_topmost(RuneWinWindow *w, int32_t on) {
    SetWindowPos(w->hwnd, on ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    refresh_taskbar(w);
}
void rune_win_center(RuneWinWindow *w) {
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    RECT r;
    MONITORINFO monitor = {.cbSize = sizeof(monitor)};
    if (GetWindowRect(w->hwnd, &r) &&
        GetMonitorInfoW(MonitorFromWindow(w->hwnd, MONITOR_DEFAULTTONEAREST), &monitor))
        SetWindowPos(w->hwnd, NULL, (monitor.rcWork.left + monitor.rcWork.right - (r.right-r.left))/2,
                     (monitor.rcWork.top + monitor.rcWork.bottom - (r.bottom-r.top))/2,
                     0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    if (previous) SetThreadDpiAwarenessContext(previous);
}
void rune_win_flash(RuneWinWindow *w, int32_t on) {
    rune_win_request_attention(w, on ? FLASHW_TRAY : FLASHW_STOP, on ? 2 : 0);
}
void rune_win_request_attention(RuneWinWindow *w, uint32_t flags, uint32_t count) {
    if (!w || !w->hwnd) return;
    if (flags != FLASHW_STOP) {
        if (w->lifecycle.concealed || !IsWindowVisible(w->hwnd)) return;
        QUERY_USER_NOTIFICATION_STATE state;
        if (GetForegroundWindow() == w->hwnd || FAILED(SHQueryUserNotificationState(&state)) ||
            state != QUNS_ACCEPTS_NOTIFICATIONS) return;
    }
    FLASHWINFO info = {sizeof(info), w->hwnd, flags, count, 0};
    FlashWindowEx(&info);
}
void *rune_win_hwnd(RuneWinWindow *w) { return w->hwnd; }
int32_t rune_win_drag_target_visible(RuneWinWindow *w) {
    return w && w->hwnd && !w->lifecycle.concealed && !w->click_through && !w->opacity_zero &&
           IsWindowVisible(w->hwnd) && !IsIconic(w->hwnd);
}
uint64_t rune_win_drag_top_window_at(int32_t x, int32_t y) {
    POINT point = {x, y};
    HWND child = WindowFromPoint(point);
    HWND root = child ? GetAncestor(child, GA_ROOT) : NULL;
    return (uint64_t)(uintptr_t)(root ? root : child);
}
int32_t rune_win_refresh_hz(RuneWinWindow *w) {
    const ULONGLONG now = GetTickCount64();
    if (now < w->refresh_expires) return w->refresh_hz;
    MONITORINFOEXW info = {0};
    DEVMODEW mode = {0};
    info.cbSize = sizeof(info);
    mode.dmSize = sizeof(mode);
    HMONITOR monitor = MonitorFromWindow(w->hwnd, MONITOR_DEFAULTTONEAREST);
    w->refresh_hz = monitor && GetMonitorInfoW(monitor, (MONITORINFO *)&info) &&
        EnumDisplaySettingsW(info.szDevice, ENUM_CURRENT_SETTINGS, &mode) &&
        mode.dmDisplayFrequency > 1 ? (int32_t)mode.dmDisplayFrequency : 0;
    w->refresh_expires = now + 1000;
    return w->refresh_hz;
}
void rune_win_exit(RuneWinWindow *w) {
    w->running = 0;
    // Another window on this UI thread can be running User32's modal menu loop.
    EndMenu();
    PostMessageW(w->hwnd, WM_NULL, 0, 0);
}
int32_t rune_win_present_paced(RuneWinWindow *w) {
    return (!w->cpu_first || w->handed) && (w->dxgi ? w->vsync_requested : w->vsync);
}

void rune_win_set_vsync(RuneWinWindow *w, int32_t enabled) {
    w->vsync_requested = enabled != 0;
    if (w->gl && wglGetCurrentContext() == w->gl && rune_wgl_swap_interval(w->vsync_requested)) {
        w->vsync = w->vsync_requested;
    }
}

void rune_win_set_surface_limit(RuneWinWindow *w, uint32_t limit) {
    if (w) w->lifecycle.max_surface_dimension = limit;
}

void rune_win_set_menu_query(RuneWinWindow *w, RuneWinMenuQueryScope query) {
    if (w) w->menu_query = query;
}

static void finish_presentation(RuneWinWindow *w, int width, int height) {
    if (w->painting_input_generation == w->input_generation) clear_input_frame(w);
    BOOL first = !w->lifecycle.presented;
    rune_lifecycle_presented(w->hwnd, &w->lifecycle, width, height);
    if (!first) return;
    if (w->defer_startup_hooks) KillTimer(w->hwnd, ready_timer);
    if (!w->defer_startup_hooks) rune_lifecycle_install_session_lock(w->hwnd, &w->lifecycle);
}

int32_t rune_win_cpu_paint_owed(RuneWinWindow *w) {
    return w && tracks_cpu_paint(w) && (w->paint_wake.exposed || w->dib.retry_full);
}

int32_t rune_win_cpu_pace(RuneWinWindow *w, int32_t delay_us) {
    if (!w) return 0;
    if (delay_us <= 0 || !tracks_cpu_paint(w)) {
        rune_cpu_pace_disarm(&w->cpu_pace);
        return 0;
    }
    return rune_cpu_pace_arm(&w->cpu_pace, w->hwnd, delay_us);
}

int32_t rune_win_cpu_uncovered(RuneWinWindow *w) {
    return w && w->hwnd && tracks_cpu_paint(w) &&
        rune_dib_window_uncovered(IsWindowVisible(w->hwnd), IsIconic(w->hwnd),
                                  w->lifecycle.concealed, w->lifecycle.cloaked);
}

int32_t rune_win_cpu_submit(RuneWinWindow *w, const uint8_t *pixels, size_t length,
                            int32_t width, int32_t height, int32_t stride_bytes,
                            const int32_t *damage, int32_t count, int32_t full,
                            const int32_t *scroll, const int32_t *uploads, int32_t upload_count,
                            int32_t allow_async) {
    if (!w || !tracks_cpu_paint(w) || !IsWindowVisible(w->hwnd) || IsIconic(w->hwnd)) return 0;
    BOOL region = GetUpdateRect(w->hwnd, NULL, FALSE);
    BOOL scoped = !w->paint_wake.depth;
    if (scoped) rune_paint_step(&w->paint_wake, RunePaintBeginScoped, region);
    UINT dpi = dpi_for(w->hwnd);
    rune_win_dib_collect(&w->dib);
    RuneBlitDecision decision = rune_dib_decide(rune_paint_owed(&w->paint_wake, region),
        full || width != w->dib.width || height != w->dib.height, dpi != w->dib_dpi,
        !w->dib.pixels || w->dib.retry_full, count > 0);
    uint64_t generation = w->dib.generation;
    int32_t result = rune_win_dib_submit(&w->dib, w->hwnd, pixels, length, width, height, stride_bytes,
        damage, count, decision == RuneBlitAll, scroll, uploads, upload_count,
        allow_async && !w->in_size_move && decision == RuneBlitDirty);
    if (result > 0 && generation == w->dib.generation) {
        result = 3;
    } else if (result > 0) {
        w->dib_dpi = dpi;
        if (decision == RuneBlitAll) rune_paint_step(&w->paint_wake, RunePaintAcknowledge, 0);
        finish_presentation(w, width, height);
    } else if (result < 0) {
        // Keep the previous picture visible and repair synchronously on the
        // next paint, even if the CPU painter reports no additional damage.
        ask_redraw(w);
    }
    if (scoped) finish_internal_paint(w);
    return result;
}

int32_t rune_win_cpu_present(RuneWinWindow *w, const uint8_t *pixels, int32_t width,
                             int32_t height, int32_t stride_bytes, const int32_t *rects,
                             int32_t count, int32_t full) {
    size_t length = height > 0 && stride_bytes > 0 && (uint64_t)height * stride_bytes <= SIZE_MAX ?
        (size_t)height * stride_bytes : 0;
    return rune_win_cpu_submit(w, pixels, length, width, height, stride_bytes, rects, count,
                               full, NULL, rects, count, 0) > 0;
}

static int prepare_wgl_visual(RuneWinWindow *w) {
    RECT client, child;
    if (!GetClientRect(w->hwnd, &client) || !GetClientRect(w->gl_child, &child)) return -1;
    if (IsRectEmpty(&client)) return 0;
    if (!EqualRect(&client, &child) &&
        !SetWindowPos(w->gl_child, NULL, 0, 0, client.right, client.bottom,
                      SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)) return -1;
    if (!(GetWindowLongPtrW(w->gl_child, GWL_STYLE) & WS_VISIBLE)) {
        if (w->dib.pixels) {
            // A hidden WGL default framebuffer doesn't own its pixels. The child must
            // already be visible to render. Cover it with the last DIB until its swap.
            if (client.right != w->dib.width || client.bottom != w->dib.height) {
                ask_redraw(w);
                return 0;
            }
            if (w->dib.capacity_width > INT32_MAX / 4) return -1;
            w->cover = rune_wgl_cover(w->gl_child, w->dib.pixels, w->dib.width,
                                      w->dib.height, w->dib.capacity_width * 4);
            if (!w->cover) return -1;
        }
        ShowWindow(w->gl_child, SW_SHOWNOACTIVATE);
        if (!IsWindowVisible(w->gl_child)) return -1;
    }
    return 1;
}

const char *rune_win_whole_frames_reason(RuneWinWindow *w) {
    return w ? rune_dxgi_whole_frames_reason(w->dxgi) : NULL;
}

RuneWinSurfaceCheck rune_win_check_surface(RuneWinWindow *w) {
    RuneWinSurfaceCheck check = {0};
    RECT client;
    if (!w || !w->hwnd || !GetClientRect(w->hwnd, &client)) return check;
    check.width = (uint32_t)max(0, client.right);
    check.height = (uint32_t)max(0, client.bottom);
    check.minimized = IsIconic(w->hwnd);
    check.visual = rune_dxgi_uses_visual(w->dxgi);
    check.transparent = w->transparent || w->video_transparent;
    check.topmost = w->dxgi_topmost;
    check.desired_topmost = w->transparent && w->composition_topmost;
    check.generation = w->dxgi_epoch;
    check.warp = rune_dxgi_is_warp(w->dxgi);
    // This probe must leave a healthy composition target and its identity
    // intact, including during a resize drag when another chain is active.
    check.handover_valid = !w->replace_visual && !w->gpu_failed &&
        (w->dxgi ? rune_dxgi_valid(w->dxgi) : !w->handed || IsWindow(w->gl_child));
    return check;
}

void rune_win_direct_warp_hwnd(RuneWinWindow *w, int32_t direct) {
    if (w && w->cpu_first && !w->handed) w->direct_warp_hwnd = direct != 0;
}

void rune_win_invalidate_visual(RuneWinWindow *w, int32_t prefer_hwnd) {
    if (!w) return;
    w->replace_visual = 1;
    if (!w->rebinding_visual) w->prefer_hwnd = prefer_hwnd;
    w->rebinding_visual = 1;
}

int32_t rune_win_rebinding_visual(RuneWinWindow *w) {
    return w && w->rebinding_visual;
}

int32_t rune_win_take_frame_slot(RuneWinWindow *w) {
    return rune_win_take_frame_slot_configuring(w, NULL);
}

int32_t rune_win_take_frame_slot_configuring(RuneWinWindow *w, int32_t *configuration) {
    if (configuration) *configuration = S_FALSE;
    if (w->pending_context_loss) return -1;
    // The final CPU frame must be visible before any GPU visual can cover
    // it. WGL may also allocate its cover directly from the retained DIB.
    if (tracks_cpu_paint(w)) rune_win_dib_drain(&w->dib);
    int layered = (GetWindowLongPtrW(w->hwnd, GWL_EXSTYLE) & WS_EX_LAYERED) != 0;
    if (w->cpu_first && (!w->gl || w->gpu_failed)) return -1;
    const int alpha = w->transparent || w->video_transparent;
    const int topmost = w->transparent && w->composition_topmost;
    // Wait for acquisition with the WGL context current to retire the
    // interop resources. A WTS callback can arrive during another draw.
    if (w->replace_visual) {
        w->replace_visual = 0;
        if (w->dxgi) rune_dxgi_close(w->dxgi, 1);
        w->dxgi = NULL;
        w->checked_dxgi = 0;
    }
    if (w->dxgi && ((alpha || rune_dxgi_video_vrr_guard(w->dxgi)) != w->dxgi_transparent ||
                    topmost != w->dxgi_topmost || layered || w->overlay)) {
        // The alpha mode of a composition swap chain is immutable. Retire its
        // latency wait and shared GL resources only with this context current.
        rune_dxgi_close(w->dxgi, 1);
        w->dxgi = NULL;
        w->checked_dxgi = 0;
    }
    if (!w->checked_dxgi && !w->overlay && !layered) {
        w->checked_dxgi = 1;
        w->dxgi_transparent = alpha;
        w->dxgi_topmost = topmost;
        // Open a switchable visual on systems with DWMWA_SYSTEMBACKDROP_TYPE.
        // An ordinary opaque GPU window can fall back to the HWND swap chain.
        if (w->rebinding_visual && w->prefer_hwnd && !alpha)
            w->dxgi = rune_dxgi_open(w->hwnd, WM_APP + 0x7b5);
        else if (w->cpu_first && w->direct_warp_hwnd && !alpha && !w->rebinding_visual)
            w->dxgi = rune_dxgi_open_warp_handover(w->hwnd, WM_APP + 0x7b5);
        else if (w->cpu_first || alpha || rune_win_os_build() >= 22621)
            w->dxgi = rune_dxgi_open_visual(w->hwnd, WM_APP + 0x7b5, w->cpu_first, alpha,
                                            w->transparent && w->composition_topmost);
        if (!w->dxgi && w->video_transparent && !w->transparent) {
            // An optional video promotion must never cost the window its working GPU surface.
            w->video_transparent = 0;
            w->dxgi_transparent = 0;
            w->dxgi = rune_dxgi_open_visual(w->hwnd, WM_APP + 0x7b5, w->cpu_first, 0, 0);
        }
        if (rune_dxgi_video_vrr_guard(w->dxgi)) w->dxgi_transparent = 1;
        if (!w->dxgi && !w->cpu_first && !w->transparent)
            w->dxgi = rune_dxgi_open(w->hwnd, WM_APP + 0x7b5);
        if (w->dxgi && ++w->dxgi_epoch == 0) ++w->dxgi_epoch;
    }
    if (w->rebinding_visual && !w->dxgi) return -1;
    if (w->dxgi) {
        int ready = rune_dxgi_prepare(w->dxgi, configuration);
        w->slot_timer = ready == 0 && w->painting_timer && !w->input_frame_pending &&
                        w->redraw != redraw_again && !w->in_size_move;
        if (ready >= 0) return ready;
        if (w->rebinding_visual) return -1;
        if (w->cpu_first) { w->gpu_failed = 1; return -1; }
        rune_dxgi_close(w->dxgi, 1);
        w->dxgi = NULL;
    }
    if (!w->cpu_first) return 1;
    // A handed-over window may switch from a DXGI visual to WGL when
    // layering is requested or a replacement visual cannot be created.
    if (w->handed && w->gl_child && IsWindowVisible(w->gl_child)) return 1;
    int ready = prepare_wgl_visual(w);
    if (ready < 0) w->gpu_failed = 1;
    return ready;
}

int32_t rune_win_copy_buffers(RuneWinWindow *w, int width, int height) {
    return w && w->dxgi ? rune_dxgi_copy_buffers(w->dxgi, width, height) : 0;
}

int32_t rune_win_swap_damage(RuneWinWindow *w, int width, int height, const int32_t *rects, int count) {
    return rune_win_swap_damage_copy(w, width, height, rects, count, NULL, 0);
}

int32_t rune_win_swap_damage_copy(RuneWinWindow *w, int width, int height, const int32_t *rects, int count,
                                  const int32_t *copies, int copy_count) {
    if (w->pending_context_loss) return 0;
    if (w->cpu_first && (!w->gl || w->gpu_failed)) return 0;
    int presented = 0;
    if (w->dxgi) {
        presented = rune_dxgi_present_copy(w->dxgi, width, height, rects, count, w->vsync_requested, copies, copy_count);
        if (!presented) {
            if (w->rebinding_visual) return 0;
            if (w->cpu_first) { w->gpu_failed = 1; return 0; }
            rune_dxgi_close(w->dxgi, 1);
            w->dxgi = NULL;
        }
    }
    if (!presented) {
        if (!w->dc || (w->cpu_first && (!w->gl_child || !IsWindowVisible(w->gl_child)))) return 0;
        if (w->cover) rune_lazy_glFinish();
        if (!SwapBuffers(w->dc) || (w->cover && (FAILED(DwmFlush()) || !rune_wgl_uncover(w->cover)))) {
            if (w->cpu_first) {
                ShowWindow(w->gl_child, SW_HIDE);
                w->gpu_failed = 1;
            }
            return 0;
        }
        if (w->cover) {
            rune_wgl_cover_free(w->cover);
            w->cover = NULL;
        }
    }
    w->rebinding_visual = w->prefer_hwnd = 0;
    if (w->cpu_first && w->dxgi && w->gl_child && IsWindowVisible(w->gl_child))
        ShowWindow(w->gl_child, SW_HIDE);
    if (w->cpu_first && !w->handed) {
        w->handed = 1;
        rune_paint_step(&w->paint_wake, RunePaintDrop, 0);
        rune_paint_step(&w->paint_wake, RunePaintAcknowledge, 0);
        rune_win_dib_dispose(&w->dib);
    }
    finish_presentation(w, width, height);
    return 1;
}
void rune_win_defer_startup_hooks(RuneWinWindow *w) { w->defer_startup_hooks = 1; }

int32_t rune_win_session_lock_result(RuneWinWindow *w) {
    return w ? rune_lifecycle_install_session_lock(w->hwnd, &w->lifecycle) : -2;
}

void rune_win_install_session_lock(RuneWinWindow *w) {
    (void)rune_win_session_lock_result(w);
}

int32_t rune_win_swap(RuneWinWindow *w) { return rune_win_swap_damage(w, 0, 0, NULL, -1); }
void rune_win_wake(RuneWinWindow *w) { PostMessageW(w->hwnd, wake_message, 0, 0); }
int rune_win_overlay_pointer(int32_t *x, int32_t *y) {
    POINT p;
    if (!GetPhysicalCursorPos(&p)) return 0;
    *x = p.x; *y = p.y;
    return 1;
}

int rune_win_overlay_bind(RuneWinWindow *w, RuneOverlayGLBinding *previous) {
    previous->dc = rune_lazy_wglGetCurrentDC();
    previous->gl = rune_lazy_wglGetCurrentContext();
    return rune_win_make_current(w);
}

void rune_win_overlay_release_pointer(RuneWinWindow *w) {
    if (GetCapture() == w->hwnd) ReleaseCapture();
}

void rune_win_overlay_restore(RuneOverlayGLBinding previous) {
    if (rune_lazy_wglGetCurrentContext() == previous.gl && rune_lazy_wglGetCurrentDC() == previous.dc) return;
    if (!rune_lazy_wglMakeCurrent(previous.dc, previous.gl)) {
        rune_lazy_wglMakeCurrent(NULL, NULL);
        if (painting_window) {
            context_activation_failed(painting_window);
        }
    }
}

void rune_win_panel_save_context(RuneOverlayGLBinding *previous) {
    previous->dc = rune_lazy_wglGetCurrentDC();
    previous->gl = rune_lazy_wglGetCurrentContext();
}

void rune_win_panel_ime_caret(RuneWinWindow *w, RuneWinWindow *root, int32_t x, int32_t y) {
    if (!w || !root || !w->hwnd || !root->hwnd) return;
    POINT point = {x, y};
    MapWindowPoints(w->hwnd, root->hwnd, &point, 1);
    rune_win_ime_caret(root, point.x, point.y);
}

int rune_win_panel_origin(RuneWinWindow *owner, int32_t *x, int32_t *y, uint32_t *dpi) {
    HWND hwnd = owner ? owner->hwnd : NULL;
    if (!hwnd || GetWindowThreadProcessId(hwnd, NULL) != GetCurrentThreadId() ||
        !IsWindowVisible(hwnd) || IsIconic(hwnd)) return 0;
    POINT point = {0};
    if (!ClientToScreen(hwnd, &point)) return 0;
    *x = point.x;
    *y = point.y;
    *dpi = dpi_for(hwnd);
    return 1;
}

int rune_win_panel_work_area(int32_t x, int32_t y, RuneWinPopupWorkArea *area) {
    HMONITOR monitor = MonitorFromPoint((POINT){x, y}, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info = {.cbSize = sizeof(info)};
    if (!monitor || !GetMonitorInfoW(monitor, &info)) return 0;
    RECT rect = info.rcWork;
    if (IsRectEmpty(&rect)) rect = info.rcMonitor;
    *area = (RuneWinPopupWorkArea){rect.left, rect.top, rect.right, rect.bottom};
    return !IsRectEmpty(&rect);
}

int rune_win_panel_setup(RuneWinWindow *w, RuneWinWindow *owner, int passive) {
    if (!w || !owner || !owner->hwnd || !w->hwnd || owner == w) return 0;
    rune_win_configure(w, (RuneWinOptions){.borderless = 1});
    if (!rune_win_overlay_setup(w, 0)) return 0;
    SetLastError(0);
    if (!SetWindowLongPtrW(w->hwnd, GWLP_HWNDPARENT, (LONG_PTR)owner->hwnd) && GetLastError()) return 0;
    w->popup = 1;
    if (passive && !rune_win_click_through(w, 1)) return 0;
    // Keep a square RGBA surface for custom Rune corners and shadows on Windows 11.
    DWORD corner = 1;  // DWMWCP_DONOTROUND
    COLORREF border = 0xfffffffe; // DWMWA_COLOR_NONE
    DwmSetWindowAttribute(w->hwnd, 33, &corner, sizeof(corner));
    DwmSetWindowAttribute(w->hwnd, 34, &border, sizeof(border));
    return 1;
}

int rune_win_panel_place(RuneWinWindow *w, int32_t x, int32_t y, int32_t width, int32_t height, int reveal) {
    if (!w || !w->hwnd || width <= 0 || height <= 0) return 0;
    DPI_AWARENESS_CONTEXT old = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    UINT flags = SWP_NOACTIVATE | SWP_NOOWNERZORDER | (reveal ? SWP_SHOWWINDOW : SWP_NOZORDER);
    BOOL ok = SetWindowPos(w->hwnd, HWND_TOP, x, y, width, height, flags);
    if (old) SetThreadDpiAwarenessContext(old);
    return !!ok;
}

void rune_win_panel_close(RuneWinWindow *w) {
    if (!w) return;
    w->dispatch = NULL;
    w->context = NULL;
    w->running = 0;
    if (w->hwnd) {
        rune_win_overlay_release_pointer(w);
        ShowWindow(w->hwnd, SW_HIDE);
    }
    if (!dispatch_depth) { rune_win_destroy(w); return; }
    w->retired_next = retired_popups;
    retired_popups = w;
    PostThreadMessageW(GetCurrentThreadId(), WM_NULL, 0, 0);
}
void rune_win_overlay_place(RuneWinWindow *w, int32_t x, int32_t y, int32_t width, int32_t height) {
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    SetWindowPos(w->hwnd, NULL, x, y, width > 0 ? width : 1, height > 0 ? height : 1,
                 SWP_NOZORDER | SWP_NOACTIVATE);
    if (previous) SetThreadDpiAwarenessContext(previous);
}
static int apply_overlay_styles(RuneWinWindow *w, int can_take_keys) {
    HWND hwnd = w->hwnd;
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    LONG_PTR no_activate = can_take_keys ? 0 : WS_EX_NOACTIVATE;
    LONG_PTR layered = w->cpu_first || !w->overlay_omit_layered ? WS_EX_LAYERED : 0;
    LONG_PTR next = (style & ~(WS_EX_APPWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED))
        | layered | WS_EX_TOOLWINDOW | no_activate;
    SetLastError(0);
    if (next != style && !SetWindowLongPtrW(hwnd, GWL_EXSTYLE, next) && GetLastError()) return 0;
    return 1;
}
uint32_t rune_win_os_build(void) {
    uint32_t build = 0;
    return rune_procwatch_windows_version(NULL, NULL, &build) ? build : 0;
}

void rune_win_composition_topmost(RuneWinWindow *w, int enabled) {
    if (w && !w->checked_dxgi) w->composition_topmost = enabled != 0;
}

int32_t rune_win_material_available(RuneWinWindow *w) {
    // The first DXGI frame may still be over the CPU handover. Checking
    // the prepared visual directly lets that first frame use Acrylic.
    return w && w->hwnd && w->transparent && !w->composition_topmost && !w->overlay &&
           !w->gpu_failed && w->dxgi_transparent && rune_dxgi_hardware_visual(w->dxgi);
}

int32_t rune_win_material_saver(RuneWinWindow *w) {
    if (!w || !w->hwnd) return 0;
    if (!w->material_power_started) {
        w->material_power_started = 1;
        w->material_power[0] = RegisterPowerSettingNotification(w->hwnd, &rune_battery_saving, DEVICE_NOTIFY_WINDOW_HANDLE);
        w->material_power[1] = RegisterPowerSettingNotification(w->hwnd, &rune_energy_saving, DEVICE_NOTIFY_WINDOW_HANDLE);
    }
    return w->material_savers != 0;
}

int32_t rune_win_material_topmost(RuneWinWindow *w, int32_t topmost) {
    if (!w || (topmost && !rune_win_material_available(w))) return E_NOINTERFACE;
    return rune_dxgi_set_topmost(w->dxgi, topmost);
}

int32_t rune_win_backdrop_surface(RuneWinWindow *w) {
    if (!w || !w->hwnd || w->gpu_failed || w->overlay ||
        (GetWindowLongPtrW(w->hwnd, GWL_EXSTYLE) & WS_EX_LAYERED)) return 0;
    if (!w->checked_dxgi || (w->cpu_first && !w->handed)) return 1;
    if (!rune_dxgi_hardware_visual(w->dxgi)) return 0;
    return w->dxgi_transparent ? 3 : 2;
}

RuneWinVideoTree rune_win_video_tree(RuneWinWindow *w) {
    if (!w || rune_win_backdrop_surface(w) != 3) return (RuneWinVideoTree){0};
    return rune_dxgi_video_tree(w->dxgi);
}

int32_t rune_win_video_alpha_held(RuneWinWindow *w) {
    return w && (w->transparent || rune_dxgi_video_vrr_guard(w->dxgi));
}

int32_t rune_win_video_alpha(RuneWinWindow *w, int32_t premultiplied) {
    if (!w || rune_win_backdrop_surface(w) < 2 || rune_win_video_alpha_held(w)) return 0;
    w->video_transparent = premultiplied != 0;
    return 1;
}

int32_t rune_win_set_composition_attribute(void *hwnd, uint32_t which, int32_t value) {
    if (!hwnd || (which != 2 && which != 20 && which != 38)) return (int32_t)E_INVALIDARG;
    return (int32_t)DwmSetWindowAttribute((HWND)hwnd, which, &value, sizeof(value));
}

// WGL windows already have an RGBA backbuffer. Switch the composition
// policy without replacing the HWND or the caller's GL context.
int rune_win_surface_transparent(RuneWinWindow *w, int transparent) {
    if (!w || !w->hwnd) return 0;
    DWM_BLURBEHIND blur = {.dwFlags = DWM_BB_ENABLE, .fEnable = transparent != 0};
    if (transparent) {
        blur.hRgnBlur = CreateRectRgn(0, 0, -1, -1);
        if (!blur.hRgnBlur) return 0;
        blur.dwFlags |= DWM_BB_BLURREGION;
    }
    HRESULT result = DwmEnableBlurBehindWindow(w->hwnd, &blur);
    if (blur.hRgnBlur) DeleteObject(blur.hRgnBlur);
    if (SUCCEEDED(result)) {
        w->transparent = transparent != 0;
        if (!w->dxgi && w->dxgi_transparent != w->transparent) w->checked_dxgi = 0;
    }
    return SUCCEEDED(result);
}

int rune_win_overlay_setup_mode(RuneWinWindow *w, int can_take_keys, int omit_layered) {
    if (!w || !w->hwnd) return 0;
    w->overlay_omit_layered = omit_layered != 0;
    HWND hwnd = w->hwnd;
    if (!apply_overlay_styles(w, can_take_keys)) return 0;
    // SetLayeredWindowAttributes disables UpdateLayeredWindowIndirect until
    // WS_EX_LAYERED is toggled. CPU overlays use the latter for every frame.
    if (!w->cpu_first) {
        if (!w->overlay_omit_layered && !SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA)) return 0;
        if (!rune_win_surface_transparent(w, 1)) return 0;
    }
    w->overlay = 1;
    w->overlay_keys = can_take_keys != 0;
    SetPropW(hwnd, L"RuneOverlayWindow", (HANDLE)1);
    return 1;
}
int rune_win_overlay_setup(RuneWinWindow *w, int can_take_keys) {
    return rune_win_overlay_setup_mode(w, can_take_keys, 0);
}
int32_t rune_win_overlay_layered(RuneWinWindow *w, const uint8_t *pixels,
                                 int32_t width, int32_t height, int32_t stride_bytes,
                                 int32_t x, int32_t y, uint8_t alpha, const int32_t *dirty) {
    if (!w || !w->hwnd || !w->overlay || !w->cpu_first) return 0;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    int32_t copied = rune_win_dib_layered(&w->dib, w->hwnd, pixels, width, height, stride_bytes, x, y, alpha, dirty);
    if (previous) SetThreadDpiAwarenessContext(previous);
    return copied;
}
void rune_win_overlay_discard(RuneWinWindow *w) {
    if (w && w->overlay && w->cpu_first) rune_win_dib_dispose(&w->dib);
}
int rune_win_overlay_promote(RuneWinWindow *w) {
    if (!w || !w->hwnd || !w->cpu_first || !w->overlay || w->gl) return 0;
    rune_win_overlay_discard(w);
    w->dc = GetDC(w->hwnd);
    if (!w->dc || rune_wgl_configure(w->dc, &w->gl, &w->vsync)) return 0;
    w->cpu_first = 0;
    return rune_win_overlay_setup_mode(w, w->overlay_keys, w->overlay_omit_layered);
}
int rune_win_overlay_set_keys(RuneWinWindow *w, int can_take_keys) {
    if (!w || !w->hwnd || !w->overlay) return 0;
    w->overlay_keys = can_take_keys != 0;
    return apply_overlay_styles(w, w->overlay_keys);
}
int rune_win_overlay_request_keys(RuneWinWindow *w) {
    if (!w || !w->hwnd || !w->overlay || !w->overlay_keys || !IsWindowVisible(w->hwnd)) return 0;
    if (!AllowSetForegroundWindow(GetCurrentProcessId())) return 0;
    SetForegroundWindow(w->hwnd);
    return 1;
}
int rune_win_overlay_work_area(int32_t x, int32_t y, int32_t *top, int32_t *bottom) {
    POINT p = {x,y};
    MONITORINFO info = {.cbSize = sizeof(info)};
    if (!GetMonitorInfoW(MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &info)) return 0;
    *top = info.rcWork.top; *bottom = info.rcWork.bottom;
    return 1;
}
int rune_win_overlay_exclude(RuneWinWindow *w, int on) { return SetWindowDisplayAffinity(w->hwnd, on ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE); }
void rune_win_overlay_alpha(RuneWinWindow *w, uint8_t alpha) {
    if (!w->cpu_first && !w->overlay_omit_layered) SetLayeredWindowAttributes(w->hwnd, 0, alpha, LWA_ALPHA);
}
void rune_win_overlay_raise(RuneWinWindow *w) { SetWindowPos(w->hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); }
void rune_win_overlay_due(RuneWinWindow *w, uint32_t after_ms) {
    KillTimer(w->hwnd, overlay_timer);
    if (after_ms) SetTimer(w->hwnd, overlay_timer, after_ms, NULL);
}
void rune_win_overlay_observed(RuneWinWindow *w) { PostMessageW(w->hwnd, overlay_message, 0, 0); }
void rune_win_dark_title(RuneWinWindow *w, int32_t dark) {
    BOOL dark_value = dark != 0;
    DwmSetWindowAttribute(w->hwnd, 20, &dark_value, sizeof(dark_value));
}
void rune_win_set_app_icon(RuneWinWindow *w, uint16_t resource, const uint8_t *small, const uint8_t *big) {
    if (!w || !w->hwnd) return;
    HICON next[2] = {NULL, NULL};
    if (small && big) {
        next[0] = rune_win_icon_rgba(small, 32, 32);
        next[1] = rune_win_icon_rgba(big, 256, 256);
    } else if (resource) {
        HINSTANCE instance = GetModuleHandleW(NULL);
        next[0] = (HICON)LoadImageW(instance, MAKEINTRESOURCEW(resource), IMAGE_ICON, 32, 32, LR_DEFAULTCOLOR);
        next[1] = (HICON)LoadImageW(instance, MAKEINTRESOURCEW(resource), IMAGE_ICON, 128, 128, LR_DEFAULTCOLOR);
    }
    HICON *owned[] = {&w->small_icon, &w->big_icon};
    for (int i = 0; i < 2; ++i) {
        if (!next[i]) continue;
        SendMessageW(w->hwnd, WM_SETICON, i ? ICON_BIG : ICON_SMALL, (LPARAM)next[i]);
        if (*owned[i]) DestroyIcon(*owned[i]);
        *owned[i] = next[i];
    }
}

void rune_win_set_title(RuneWinWindow *w, const uint16_t *title) { SetWindowTextW(w->hwnd, (const wchar_t *)title); }
void rune_win_show(RuneWinWindow *w, int32_t show) {
    if (show) {
        if (IsWindowVisible(w->hwnd) && !IsIconic(w->hwnd)) return;
        if (!w->overlay && w->fullscreen && !w->lifecycle.presented)
            rune_lifecycle_hold_transition(w->hwnd, &w->lifecycle, FALSE);
        else if (!w->overlay) rune_lifecycle_hold(w->hwnd, &w->lifecycle, FALSE);
        show_configured_window(w, TRUE);
    } else {
        ShowWindow(w->hwnd, SW_HIDE);
        rune_lifecycle_lift(w->hwnd, &w->lifecycle, FALSE);
        if (w->lifecycle.concealed) rune_win_set_concealed(w, FALSE);
    }
}
void rune_win_minimize(RuneWinWindow *w) {
    DWORD style = w->fullscreen ? w->windowed_style : (DWORD)GetWindowLongPtrW(w->hwnd, GWL_STYLE);
    // The Swift host checks the configured button and resize policy.
    // A borderless WS_POPUP has no native caption style to test.
    if (IsWindowVisible(w->hwnd) && !IsIconic(w->hwnd) && !w->click_through && !w->overlay &&
        (style & (WS_POPUP | WS_MINIMIZEBOX))) ShowWindow(w->hwnd, SW_MINIMIZE);
}
int32_t rune_win_focus_shown(RuneWinWindow *w) {
    if (!w || w->no_activate || !IsWindowVisible(w->hwnd)) return 0;
    rune_restore_minimized(w->hwnd, TRUE);
    rune_win_focus(w);
    return 1;
}
void rune_win_focus(RuneWinWindow *w) {
    if (w->no_activate) return;
    SetForegroundWindow(w->hwnd);
    SetFocus(w->hwnd);
}

/* Restoring through ShowWindow can reveal a hidden window, take focus
   or flash its normal frame. Clear just WS_MAXIMIZE, then recompute the
   non-client area at the target frame in the same SetWindowPos. */
static UINT window_position_flags(HWND hwnd) {
    UINT flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER;
    if (IsZoomed(hwnd)) {
        LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
        SetWindowLongPtrW(hwnd, GWL_STYLE, style & ~(LONG_PTR)WS_MAXIMIZE);
        flags |= SWP_FRAMECHANGED;
    }
    return flags;
}

static void apply_window_position(HWND hwnd, UINT flags, int move, int x, int y,
                                  int resize, int width, int height) {
    if (!move) flags |= SWP_NOMOVE;
    if (!resize) flags |= SWP_NOSIZE;
    if (move || resize || (flags & SWP_FRAMECHANGED))
        SetWindowPos(hwnd, NULL, x, y, width, height, flags);
}

void rune_win_place_frame(RuneWinWindow *w, int32_t move, int32_t x, int32_t y,
                          int32_t resize, double width, double height) {
    if (!w || !w->hwnd || (!move && !resize)) return;
    w->maximize_on_show = 0;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    UINT flags = window_position_flags(w->hwnd);
    UINT dpi = dpi_for(w->hwnd);
    RECT rect = client_to_window(w->hwnd, width, height, dpi);
    apply_window_position(w->hwnd, flags, move, x, y, resize, rect.right-rect.left, rect.bottom-rect.top);
    if (previous) SetThreadDpiAwarenessContext(previous);
}

void rune_win_set_aspect_ratio(RuneWinWindow *w, float width, float height, RuneWinSizingAdjust adjust) {
    if (!w) return;
    w->aspect_width = width;
    w->aspect_height = height;
    w->adjust_sizing = width > 0 && height > 0 ? adjust : NULL;
}

void rune_win_set_size_limits(RuneWinWindow *w, int32_t min_w, int32_t min_h, int32_t max_w, int32_t max_h) {
    w->min_width = min_w;
    w->min_height = min_h;
    w->max_width = max_w;
    w->max_height = max_h;
}

void rune_win_set_outer_frame(RuneWinWindow *w, int32_t x, int32_t y, int32_t width, int32_t height) {
    if (!w || !w->hwnd || width < 1 || height < 1) return;
    w->maximize_on_show = 0;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w->hwnd));
    RECT current;
    if (GetWindowRect(w->hwnd, &current)) {
        UINT flags = window_position_flags(w->hwnd);
        int move = x != current.left || y != current.top;
        int resize = width != current.right - current.left || height != current.bottom - current.top;
        apply_window_position(w->hwnd, flags, move, x, y, resize, width, height);
    }
    if (previous) SetThreadDpiAwarenessContext(previous);
}

void rune_win_place(RuneWinWindow *w, int32_t move, int32_t x, int32_t y,
                    int32_t resize, int32_t width, int32_t height) {
    rune_win_place_frame(w, move, x, y, resize, width, height);
}

static void read_restore_frame(HWND hwnd, UINT dpi, RuneWinPlacement *out) {
    WINDOWPLACEMENT placement = {.length = sizeof(placement)};
    if (!GetWindowPlacement(hwnd, &placement)) return;
    RECT normal = placement.rcNormalPosition;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (!(ex & WS_EX_TOOLWINDOW)) {
        // GetWindowPlacement uses workspace coordinates for ordinary top-level windows.
        MONITORINFO monitor = {.cbSize = sizeof(monitor)};
        if (!GetMonitorInfoW(MonitorFromRect(&normal, MONITOR_DEFAULTTONEAREST), &monitor)) return;
        OffsetRect(&normal, monitor.rcWork.left - monitor.rcMonitor.left, monitor.rcWork.top - monitor.rcMonitor.top);
    }
    RECT borders = {0};
    DWORD style = (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE) & ~(WS_MAXIMIZE | WS_MINIMIZE);
    if (!AdjustWindowRectExForDpi(&borders, style, GetMenu(hwnd) != NULL, (DWORD)ex, dpi)) return;
    rune_custom_frame_adjust(hwnd, &borders, dpi);
    LONG width = normal.right - normal.left - (borders.right - borders.left);
    LONG height = normal.bottom - normal.top - (borders.bottom - borders.top);
    out->restore_x = normal.left;
    out->restore_y = normal.top;
    out->restore_width = (uint32_t)(width > 0 ? width : 1);
    out->restore_height = (uint32_t)(height > 0 ? height : 1);
    out->has_restore = 1;
}

int rune_win_frame_geometry(RuneWinWindow *w, RuneWinPlacement *out,
                            uint32_t *outer_width, uint32_t *outer_height) {
    if (!w || !w->hwnd || !out) return 0;
    HWND hwnd = w->hwnd;
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(hwnd));
    RECT outer, client;
    POINT origin = {0};
    int success = GetWindowRect(hwnd, &outer) && GetClientRect(hwnd, &client) && ClientToScreen(hwnd, &origin);
    if (success) {
        if (outer_width) *outer_width = (uint32_t)(outer.right - outer.left);
        if (outer_height) *outer_height = (uint32_t)(outer.bottom - outer.top);
        UINT dpi = dpi_for(hwnd);
        *out = (RuneWinPlacement){
            .x = outer.left, .y = outer.top, .content_x = origin.x, .content_y = origin.y,
            .width = (uint32_t)(client.right - client.left), .height = (uint32_t)(client.bottom - client.top),
            .scale = dpi / 96.0, .visible = IsWindowVisible(hwnd) && !IsIconic(hwnd),
            .maximized = IsZoomed(hwnd) != 0, .minimized = IsIconic(hwnd) != 0, .fullscreen = w->fullscreen
        };
        HMONITOR display = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO info = {.cbSize = sizeof(info)};
        if (display && GetMonitorInfoW(display, &info)) {
            out->display = (uint64_t)(uintptr_t)display;
            out->display_x = info.rcMonitor.left;
            out->display_y = info.rcMonitor.top;
            out->display_width = (uint32_t)(info.rcMonitor.right - info.rcMonitor.left);
            out->display_height = (uint32_t)(info.rcMonitor.bottom - info.rcMonitor.top);
        }
        if (!out->fullscreen && (out->maximized || out->minimized)) read_restore_frame(hwnd, dpi, out);
    }
    if (previous) SetThreadDpiAwarenessContext(previous);
    return success;
}

int rune_win_placement(RuneWinWindow *w, RuneWinPlacement *out) {
    return rune_win_frame_geometry(w, out, NULL, NULL);
}

// Track ownership of the two extended styles together. Removing either
// reason for layering must leave the other, and any application styles, intact.
static int set_window_alpha_and_input(RuneWinWindow *w, int pass, uint8_t alpha, int zero) {
    if (!w || !w->hwnd) return 0;
    HWND hwnd = w->hwnd;
    SetLastError(ERROR_SUCCESS);
    LONG_PTR old = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (!old && GetLastError() != ERROR_SUCCESS) return 0;
    LONG_PTR base = old & ~w->added_input_styles;
    LONG_PTR style = base;
    BOOL pass_input = pass || zero || w->lifecycle.concealed;
    if (pass_input) style |= WS_EX_TRANSPARENT;
    if (w->overlay && !w->cpu_first && w->overlay_omit_layered)
        style &= ~WS_EX_LAYERED;
    else if (pass_input || alpha < 255 || ((base & WS_EX_TRANSPARENT) && (old & WS_EX_LAYERED)))
        style |= WS_EX_LAYERED;
    if (style != old) {
        SetLastError(ERROR_SUCCESS);
        if (!SetWindowLongPtrW(hwnd, GWL_EXSTYLE, style) && GetLastError() != ERROR_SUCCESS) return 0;
    }
    if (style & WS_EX_LAYERED) {
        if (!(old & WS_EX_LAYERED) || alpha < 255 || w->opacity_inverse) {
            if (!SetLayeredWindowAttributes(hwnd, 0, alpha, LWA_ALPHA)) {
                if (style != old) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, old);
                return 0;
            }
        }
    }
    w->added_input_styles = style & ~base;
    w->click_through = pass;
    w->opacity_zero = zero;
    w->opacity_inverse = 255 - alpha;
    if ((pass || zero) && !w->lifecycle.concealed && GetCapture() == hwnd) ReleaseCapture();
    if (style != old) ask_redraw(w);
    return 1;
}

int rune_win_click_through(RuneWinWindow *w, int on) {
    if (!w || !w->hwnd) return 0;
    int result = set_window_alpha_and_input(w, on != 0, 255 - w->opacity_inverse, w->opacity_zero);
    if (result) refresh_taskbar(w);
    return result;
}

int rune_win_window_opacity(RuneWinWindow *w, uint8_t alpha, int zero) {
    return w && set_window_alpha_and_input(w, w->click_through, alpha, zero != 0);
}

int rune_win_is_concealed(RuneWinWindow *w) {
    return w && w->hwnd && w->lifecycle.concealed;
}

int rune_win_raise_without_focus(RuneWinWindow *w) {
    return w && w->hwnd && IsWindowVisible(w->hwnd) &&
        SetWindowPos(w->hwnd, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

int rune_win_set_concealed(RuneWinWindow *w, int on) {
    if (!w || !w->hwnd || w->overlay) return 0;
    BOOL was = w->lifecycle.concealed, next = on != 0;
    if (!IsWindowVisible(w->hwnd) && !(was && !next)) return 0;
    if (was == next) return 1;
    // Temporary startup/full-screen cloaks and user concealment independently
    // own DWM visibility. Changing one must leave the other in force.
    if (!w->lifecycle.cloaked &&
        FAILED(DwmSetWindowAttribute(w->hwnd, DWMWA_CLOAK, &next, sizeof(next)))) return 0;
    w->lifecycle.concealed = next;
    if (set_window_alpha_and_input(w, w->click_through, 255 - w->opacity_inverse, w->opacity_zero)) return 1;
    w->lifecycle.concealed = was;
    if (!w->lifecycle.cloaked) DwmSetWindowAttribute(w->hwnd, DWMWA_CLOAK, &was, sizeof(was));
    return 0;
}

static void replace_cursor(RuneWinWindow *w, HCURSOR next, int owned) {
    HCURSOR old = w->custom_cursor;
    w->custom_cursor = owned ? next : NULL;
    w->cursor = next;
    POINT p;
    RECT client;
    if (GetCursorPos(&p) && WindowFromPoint(p) == w->hwnd && ScreenToClient(w->hwnd, &p) &&
        GetClientRect(w->hwnd, &client) && PtInRect(&client, p)) SetCursor(next);
    if (old) DestroyCursor(old);
}

void rune_win_cursor(RuneWinWindow *w, RuneWinCursor kind) {
    LPCWSTR id = IDC_ARROW;
    switch (kind) {
    case RUNE_CURSOR_ARROW: break;
    case RUNE_CURSOR_HAND: id = IDC_HAND; break;
    case RUNE_CURSOR_TEXT: id = IDC_IBEAM; break;
    case RUNE_CURSOR_MOVE: id = IDC_SIZEALL; break;
    case RUNE_CURSOR_DENIED: id = IDC_NO; break;
    case RUNE_CURSOR_COLUMN: id = IDC_SIZEWE; break;
    case RUNE_CURSOR_ROW: id = IDC_SIZENS; break;
    case RUNE_CURSOR_CROSS: id = IDC_CROSS; break;
    case RUNE_CURSOR_HIDDEN: id = NULL; break;
    case RUNE_CURSOR_NWSE: id = IDC_SIZENWSE; break;
    case RUNE_CURSOR_NESW: id = IDC_SIZENESW; break;
    case RUNE_CURSOR_PROGRESS: id = IDC_APPSTARTING; break;
    case RUNE_CURSOR_WAIT: id = IDC_WAIT; break;
    case RUNE_CURSOR_HELP: id = IDC_HELP; break;
    }
    replace_cursor(w, id ? LoadCursorW(NULL, id) : NULL, 0);
}

int rune_win_cursor_image(RuneWinWindow *w, const uint8_t *rgba, int32_t width, int32_t height,
                          int32_t tw, int32_t th, int32_t x_hot, int32_t y_hot, int32_t crisp) {
    if (!rgba || width < 1 || height < 1 || width > 1024 || height > 1024 ||
        tw < 1 || th < 1 || tw > 1024 || th > 1024 ||
        x_hot < 0 || y_hot < 0 || x_hot >= tw || y_hot >= th) return 0;
    BITMAPINFO info = {0};
    info.bmiHeader = (BITMAPINFOHEADER){.biSize=sizeof(BITMAPINFOHEADER), .biWidth=width,
        .biHeight=-height, .biPlanes=1, .biBitCount=32, .biCompression=BI_RGB};
    uint8_t *bits = NULL;
    HBITMAP source = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, (void **)&bits, NULL, 0);
    if (!source) return 0;
    for (int i = 0; i < width * height; ++i) {
        const uint8_t *px = rgba + i*4;
        bits[i*4+0] = (uint8_t)((px[2] * px[3] + 127)/255);
        bits[i*4+1] = (uint8_t)((px[1] * px[3] + 127)/255);
        bits[i*4+2] = (uint8_t)((px[0] * px[3] + 127)/255);
        bits[i*4+3] = px[3];
    }
    // A DIB section retains the alpha channel. StretchBlt's HALFTONE conversion can
    // clear that byte, so resample all four premultiplied channels together.
    info.bmiHeader.biWidth = tw;
    info.bmiHeader.biHeight = -th;
    uint8_t *scaled = NULL;
    HBITMAP color = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, (void **)&scaled, NULL, 0);
    HBITMAP mask = CreateBitmap(tw, th, 1, 1, NULL);
    HCURSOR cursor = NULL;
    if (color && mask) {
        for (int y = 0; y < th; ++y) for (int x = 0; x < tw; ++x) {
            float sx = ((float)x + 0.5f) * width / tw - 0.5f;
            float sy = ((float)y + 0.5f) * height / th - 0.5f;
            sx = sx < 0 ? 0 : sx > width-1 ? (float)(width-1) : sx;
            sy = sy < 0 ? 0 : sy > height-1 ? (float)(height-1) : sy;
            uint8_t *dst = scaled + (y*tw+x)*4;
            if (crisp) {
                memcpy(dst, bits+((int)(sy+0.5f)*width+(int)(sx+0.5f))*4, 4);
            } else {
                int x0=(int)sx, y0=(int)sy, x1=x0+1 < width ? x0+1 : x0, y1=y0+1 < height ? y0+1 : y0;
                float fx=sx-x0, fy=sy-y0;
                for (int k=0; k<4; ++k) {
                    float a=bits[(y0*width+x0)*4+k]*(1-fx)+bits[(y0*width+x1)*4+k]*fx;
                    float b=bits[(y1*width+x0)*4+k]*(1-fx)+bits[(y1*width+x1)*4+k]*fx;
                    dst[k]=(uint8_t)(a*(1-fy)+b*fy+0.5f);
                }
            }
        }
        ICONINFO icon = {.fIcon=FALSE, .xHotspot=(DWORD)x_hot, .yHotspot=(DWORD)y_hot,
                         .hbmMask=mask, .hbmColor=color};
        cursor = CreateIconIndirect(&icon);
    }
    if (mask) DeleteObject(mask);
    if (color) DeleteObject(color);
    DeleteObject(source);
    if (!cursor) return 0;
    replace_cursor(w, cursor, 1);
    return 1;
}

int32_t rune_win_drag_resize(RuneWinWindow *w, int32_t hit) {
    if (hit < HTLEFT || hit > HTBOTTOMRIGHT || w->fullscreen || IsZoomed(w->hwnd)
        || !(GetWindowLongPtrW(w->hwnd, GWL_STYLE) & WS_THICKFRAME)) return 0;
    if (GetCapture() == w->hwnd) ReleaseCapture();
    return PostMessageW(w->hwnd, WM_NCLBUTTONDOWN, hit, GetMessagePos()) != FALSE;
}

void rune_win_titlebar(RuneWinWindow *w, int32_t double_click) {
    if (double_click) {
        if (IsZoomed(w->hwnd) || (GetWindowLongPtrW(w->hwnd, GWL_STYLE) & WS_MAXIMIZEBOX)) {
            if (!IsWindowVisible(w->hwnd)) {
                w->maximize_on_show = !w->maximize_on_show && !IsZoomed(w->hwnd);
                if (!w->maximize_on_show) restore_hidden_placement(w);
                return;
            }
            if (IsZoomed(w->hwnd)) ShowWindow(w->hwnd, w->no_activate ? SW_SHOWNOACTIVATE : SW_RESTORE);
            else rune_show_maximized(w->hwnd, !w->no_activate);
            refresh_taskbar(w);
            if (w->click_through || w->opacity_inverse || w->opacity_zero)
                set_window_alpha_and_input(w, w->click_through, 255 - w->opacity_inverse, w->opacity_zero);
        }
    } else {
        if (GetCapture() == w->hwnd) ReleaseCapture();
        PostMessageW(w->hwnd, WM_NCLBUTTONDOWN, HTCAPTION, GetMessagePos());
    }
}

RuneWinImeLayout rune_win_ime_layout(RuneWinWindow *w) {
    RuneWinImeLayout layout = {0};
    if (!w || !w->hwnd) return layout;
    HKL hkl = GetKeyboardLayout(0);
    if (hkl != w->ime.layout) {
        w->ime.layout = hkl;
        w->ime.usesIme = ImmIsIME(hkl);
    }
    layout.hkl = (uint64_t)(UINT_PTR)hkl;
    layout.ime = w->ime.usesIme;
    layout.detached = w->ime.detached;
    w->ime.detached = FALSE;
    return layout;
}

static int32_t sync_ime(RuneWinWindow *w, RuneWinWindow *source, uint64_t owner, BOOL enabled,
                        BOOL associate, BOOL reset, BOOL update_area, const float *area, double scale) {
    if (!w || !w->hwnd) return 0;
    RuneWinIme *ime = &w->ime;
    if (ime->changing) return 0;
    BOOL changed = reset || ime->enabled != enabled || ime->owner != owner;
    if (!changed && ime->associated == associate && !update_area) return 0;
    ime->changing = TRUE;
    if (changed) {
        if (ime->enabled) cancel_focused_composition(w->hwnd);
        rune_ime_reset(ime);
        ime->owner = owner;
        ime->enabled = enabled;
    }

    // ImmAssociateContextEx can synchronously ask for the candidate position.
    // Publish the new caret and owner first, including on a switch from a popup.
    HWND source_hwnd = source ? source->hwnd : w->hwnd;
    if (update_area) rune_ime_area(ime, w->hwnd, source_hwnd, enabled ? area : NULL, scale);
    if (ime->associated != associate && ImmAssociateContextEx(w->hwnd, NULL, associate ? IACE_DEFAULT : 0)) {
        ime->associated = associate;
        if (enabled && update_area) rune_ime_area(ime, w->hwnd, source_hwnd, area, scale);
    }
    ime->changing = FALSE;
    return changed;
}

int32_t rune_win_ime_target(RuneWinWindow *w, uint64_t owner, int32_t enabled, int32_t reset) {
    return sync_ime(w, NULL, owner, enabled != 0, enabled != 0, reset != 0, FALSE, NULL, 1.0);
}

int32_t rune_win_ime_sync(RuneWinWindow *w, RuneWinWindow *source, uint64_t owner, int32_t enabled,
                          int32_t associate, int32_t reset, const float *area, double scale) {
    if (!w || !w->hwnd) return 0;
    // A parked input context is permitted only on this HWND's foreground thread.
    if (associate && !enabled && GetFocus() != w->hwnd) associate = 0;
    return sync_ime(w, source, owner, enabled != 0, associate != 0, reset != 0, TRUE, area, scale);
}

void rune_win_ime_state(RuneWinWindow *w, int32_t enabled, int32_t reset) {
    if (w) rune_win_ime_target(w, w->ime.owner, enabled, reset);
}

void rune_win_ime_area(RuneWinWindow *w, RuneWinWindow *source, const float *area, double scale) {
    if (w) rune_ime_area(&w->ime, w->hwnd, source ? source->hwnd : w->hwnd, area, scale);
}

void rune_win_ime_document(RuneWinWindow *w, const uint16_t *text, uint32_t length,
                           uint32_t feed, uint32_t word, uint32_t count) {
    if (w) rune_ime_document(&w->ime, text, length, feed, word, count);
}

void rune_win_ime_caret(RuneWinWindow *w, int32_t x, int32_t y) {
    if (!w || !w->hwnd) return;
    const double scale = dpi_for(w->hwnd) / 96.0;
    const float area[4] = {(float)(x / scale), (float)(y / scale), 0, 0};
    rune_win_ime_area(w, NULL, area, scale);
}

static void release_presenter(RuneWinWindow *w) {
    rune_wgl_worker_close(w->worker);
    w->worker = NULL;
    if (w->hwnd && w->gl_child) ShowWindow(w->gl_child, SW_HIDE);
    rune_wgl_cover_free(w->cover);
    w->cover = NULL;
    if (w->dxgi) {
        HGLRC previous = rune_lazy_wglGetCurrentContext();
        HDC previous_dc = rune_lazy_wglGetCurrentDC();
        rune_dxgi_close(w->dxgi, rune_win_make_current(w));
        w->dxgi = NULL;
        if (previous != w->gl) rune_lazy_wglMakeCurrent(previous_dc, previous);
    }
    w->replace_visual = w->rebinding_visual = w->prefer_hwnd = 0;
    w->checked_dxgi = 0;
}

void rune_win_park_gl(RuneWinWindow *w) {
    if (!w || w->overlay || !w->hwnd || !w->gl) return;
    release_presenter(w);
    rune_win_dib_dispose(&w->dib);
}

static void release_gpu(RuneWinWindow *w) {
    release_presenter(w);
    if (w->gl) {
        if (rune_lazy_wglGetCurrentContext() == w->gl) rune_lazy_wglMakeCurrent(NULL, NULL);
        rune_lazy_wglDeleteContext(w->gl);
        w->gl = NULL;
    }
    if (w->dc && w->hwnd) ReleaseDC(w->gl_child ? w->gl_child : w->hwnd, w->dc);
    w->dc = NULL;
    if (w->gl_child && w->hwnd) DestroyWindow(w->gl_child);
    w->gl_child = NULL;
    w->replace_visual = w->rebinding_visual = w->prefer_hwnd = 0;
    w->vsync = w->checked_dxgi = w->handed = w->gpu_failed = 0;
}

void rune_win_release_gl(RuneWinWindow *w) {
    if (!w || w->overlay || !w->hwnd) return;
    /* WM_PAINT can arrive before Swift has re-opened a direct WGL window.
     * A cleanly released context is never signalled as a lost device. */
    w->context_released = !w->cpu_first;
    w->pending_context_loss = 0;
    release_gpu(w);
    rune_win_dib_dispose(&w->dib);
}

void rune_win_gpu_abandon(RuneWinWindow *w) {
    if (!w || !w->cpu_first) return;
    release_gpu(w);
    if (w->hwnd) {
        // An old child or composition visual may have covered the entire parent.
        InvalidateRect(w->hwnd, NULL, FALSE);
        ask_redraw(w);
    }
}

void rune_win_manage_context_loss(RuneWinWindow *w) {
    if (w && !w->cpu_first && !w->overlay) w->managed_context = 1;
}

int32_t rune_win_recreate_gl(RuneWinWindow *w, char *error, int32_t capacity) {
    if (!w || !w->managed_context || w->cpu_first || !w->hwnd) return 0;
    /* Surface and presentation observations belong to the old context.
     * Never issue GL deletes against a failed or unrelated context. */
    if (w->dxgi) {
        rune_dxgi_close(w->dxgi, 0);
        w->dxgi = NULL;
    }
    release_gpu(w);
    w->dc = GetDC(w->hwnd);
    const char *failed = w->dc ? rune_wgl_configure(w->dc, &w->gl, NULL) : "GetDC";
    if (failed) {
        if (error && capacity > 0)
            snprintf(error, (size_t)capacity, "%s failed (Win32 error %lu)", failed, (unsigned long)GetLastError());
        return 0;
    }
    w->pending_context_loss = 0;
    w->context_released = 0;
    w->vsync = rune_wgl_swap_interval(w->vsync_requested) && w->vsync_requested;
    return 1;
}

void rune_win_destroy(RuneWinWindow *w) {
    if (!w) return;
    if (!w->popup) drain_retired_popups();
    clear_input_frame(w);
    rune_cpu_pace_close(&w->cpu_pace);
    w->dispatch = NULL;
    release_gpu(w);
    rune_win_dib_dispose(&w->dib);
    if (w->hwnd) DestroyWindow(w->hwnd);
    if (w->custom_cursor) DestroyCursor(w->custom_cursor);
    if (w->small_icon) DestroyIcon(w->small_icon);
    if (w->big_icon) DestroyIcon(w->big_icon);
    rune_ime_reset(&w->ime);
    free(w);
}
#endif
