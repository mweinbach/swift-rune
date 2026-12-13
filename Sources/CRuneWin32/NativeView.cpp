#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commctrl.h>
#include <new>
#include "RuneNativeView.h"

// The application retains its HWND while a slot moves between Rune windows.
// Keep the clip and inner HWND separate so scroll clipping never changes the
// client dimensions of an embedded browser or editor.
struct RuneWinViewSlot {
    uint64_t id;
    void *context;
    RuneWinViewEvent notify;
    HWND clip = nullptr;
    HWND body = nullptr;
    bool enabled = true;
    RuneWinViewHost *host = nullptr;
    RuneWinViewSlot *next = nullptr;
};

struct RuneWinViewHost {
    HWND window;
    void *context;
    RuneWinViewEvent notify;
    RuneWinViewSlot *slots = nullptr;
    RuneWinViewHost *next = nullptr;
    uint64_t lastActive = 0;
    bool applying = false;
    bool armed = false;
    bool pending = false;
    bool enter = false;
    bool backward = false;
    uint64_t view = 0;
    uint64_t sequence = 0;
    bool addedClipChildren = false;
};

namespace {

constexpr wchar_t clipClass[] = L"SwiftRune.NativeView.Clip.1";
constexpr wchar_t bodyClass[] = L"SwiftRune.NativeView.Body.1";
constexpr UINT_PTR subclassID = 0x52554e56;
constexpr UINT placementFlags = SWP_NOACTIVATE | SWP_NOOWNERZORDER;
thread_local HWND parking = nullptr;
thread_local size_t slotCount = 0;
thread_local RuneWinViewHost *hosts = nullptr;
thread_local HWINEVENTHOOK focusHook = nullptr;

UINT focusMessage() {
    static const UINT message = RegisterWindowMessageW(L"SwiftRune.NativeView.Focus.1");
    return message;
}

bool live(HWND hwnd) {
    return hwnd && GetWindowThreadProcessId(hwnd, nullptr) == GetCurrentThreadId();
}

bool inside(HWND root, HWND child) {
    return root && child && (child == root || IsChild(root, child));
}

bool active(RuneWinViewSlot *slot) {
    return slot && slot->host && live(slot->body) && live(slot->clip) &&
           GetParent(slot->clip) == slot->host->window;
}

RuneWinViewSlot *findSlot(RuneWinViewHost *host, uint64_t id) {
    for (auto slot = host->slots; slot; slot = slot->next) {
        if (slot->id == id && active(slot)) return slot;
    }
    return nullptr;
}

RuneWinViewSlot *focusedSlot(RuneWinViewHost *host, HWND hwnd) {
    if (!hwnd || hwnd == host->window) return nullptr;
    for (auto slot = host->slots; slot; slot = slot->next) {
        if (slot->enabled && active(slot) && IsWindowVisible(slot->clip) && inside(slot->clip, hwnd)) {
            return slot;
        }
    }
    return nullptr;
}

void resizeChild(HWND body, HWND child) {
    RECT client{};
    if (live(child) && GetParent(child) == body && GetClientRect(body, &client)) {
        SetWindowPos(child, nullptr, 0, 0, client.right, client.bottom, placementFlags | SWP_NOZORDER);
    }
}

void resizeChildren(HWND body) {
    HWND current = GetWindow(body, GW_CHILD);
    for (int i = 0; current && i < 256; ++i) {
        HWND next = GetWindow(current, GW_HWNDNEXT);
        resizeChild(body, current);
        current = next;
    }
}

bool occupied(HWND body, HWND removing = nullptr) {
    if (!live(body)) return false;
    HWND child = GetWindow(body, GW_CHILD);
    return child && (child != removing || GetWindow(child, GW_HWNDNEXT));
}

LRESULT CALLBACK slotProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto slot = reinterpret_cast<RuneWinViewSlot *>(GetWindowLongPtrW(hwnd, 0));
    if (msg == WM_ERASEBKGND) return 1;
    if (!slot) return DefWindowProcW(hwnd, msg, wParam, lParam);
    if (msg == WM_NCDESTROY) {
        SetWindowLongPtrW(hwnd, 0, 0);
        if (hwnd == slot->clip) slot->clip = nullptr;
        if (hwnd == slot->body) slot->body = nullptr;
    } else if (msg == WM_NCHITTEST && !slot->enabled) {
        return HTTRANSPARENT;
    } else if (hwnd == slot->body) {
        if (msg == WM_SIZE) {
            resizeChildren(hwnd);
            return 0;
        }
        if (msg == WM_PARENTNOTIFY && (LOWORD(wParam) == WM_CREATE || LOWORD(wParam) == WM_DESTROY)) {
            HWND child = reinterpret_cast<HWND>(lParam);
            bool creating = LOWORD(wParam) == WM_CREATE;
            if (creating) resizeChild(hwnd, child);
            if (slot->notify) {
                slot->notify(slot->context, slot->id, RUNE_VIEW_CHILDREN_CHANGED,
                             occupied(hwnd, creating ? nullptr : child));
            }
        }
        if (msg == WM_KEYDOWN && wParam == VK_TAB && !(GetKeyState(VK_CONTROL) & 0x8000) &&
            !(GetKeyState(VK_MENU) & 0x8000) && slot->enabled && slot->host) {
            slot->host->notify(slot->host->context, slot->id, RUNE_VIEW_TABBED_OUT,
                               (GetKeyState(VK_SHIFT) & 0x8000) != 0);
            return 0;
        }
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

bool registerClass(const wchar_t *name, HINSTANCE instance) {
    WNDCLASSW cls{};
    cls.hInstance = instance;
    cls.cbWndExtra = sizeof(LONG_PTR);
    cls.lpfnWndProc = slotProc;
    cls.lpszClassName = name;
    cls.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    if (RegisterClassW(&cls)) return true;
    return GetLastError() == ERROR_CLASS_ALREADY_EXISTS &&
           GetClassInfoW(instance, name, &cls) && cls.lpfnWndProc == slotProc;
}

bool ensureParking(HINSTANCE instance) {
    if (live(parking)) return true;
    if (!registerClass(clipClass, instance) || !registerClass(bodyClass, instance)) return false;
    parking = CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, clipClass, L"", WS_POPUP,
                              0, 0, 0, 0, nullptr, nullptr, instance, nullptr);
    return parking != nullptr;
}

void discardParkingIfUnused() {
    if (!slotCount && parking) {
        HWND window = parking;
        parking = nullptr;
        DestroyWindow(window);
    }
}

void candidates(HWND root, bool tabStops, HWND *out, size_t &count, unsigned depth) {
    if (depth > 128) return;
    for (HWND child = GetWindow(root, GW_CHILD); child && count < 256; child = GetWindow(child, GW_HWNDNEXT)) {
        if (!live(child) || !IsWindowEnabled(child) || !IsWindowVisible(child)) continue;
        if (!tabStops || (GetWindowLongPtrW(child, GWL_STYLE) & WS_TABSTOP)) {
            out[count++] = child;
        } else {
            candidates(child, tabStops, out, count, depth + 1);
        }
    }
}

bool focusChild(RuneWinViewSlot *slot, bool backward) {
    if (!active(slot) || !slot->enabled || !IsWindowEnabled(slot->clip) || !IsWindowVisible(slot->clip)) {
        return false;
    }
    HWND choices[256];
    size_t count = 0;
    candidates(slot->body, true, choices, count, 0);
    if (!count) candidates(slot->body, false, choices, count, 0);
    for (size_t i = 0; i < count; ++i) {
        HWND target = choices[backward ? count - 1 - i : i];
        if (!live(target) || !inside(slot->body, target)) continue;
        SetFocus(target);
        if (IsChild(slot->body, GetFocus())) return true;
    }
    return false;
}

void flushFocus(RuneWinViewHost *host) {
    host->armed = false;
    if (!host->pending || !live(host->window)) return;
    const bool enter = host->enter;
    const uint64_t id = host->view, seq = host->sequence;
    host->pending = false;
    host->applying = true;
    RuneWinViewSlot *slot = id ? findSlot(host, id) : nullptr;
    bool accepted = enter && focusChild(slot, host->backward);
    if (!accepted) {
        HWND current = GetFocus();
        if (!current || (slot && inside(slot->clip, current)) ||
            (!slot && current != host->window && inside(host->window, current))) {
            SetFocus(host->window);
        }
    }
    host->lastActive = accepted ? id : 0;
    host->applying = false;
    if (enter) host->notify(host->context, id, accepted ? RUNE_VIEW_ENTERED : RUNE_VIEW_REFUSED, seq);
}

void arm(RuneWinViewHost *host) {
    host->pending = true;
    if (host->armed) return;
    host->armed = focusMessage() && PostMessageW(host->window, focusMessage(), 0, 0);
    if (!host->armed) flushFocus(host);
}

bool noteFocus(RuneWinViewHost *host, HWND target) {
    auto slot = focusedSlot(host, target);
    if (host->applying) return slot != nullptr;
    if (!slot) {
        host->lastActive = 0;
        return false;
    }
    if (slot->id != host->lastActive) {
        host->lastActive = slot->id;
        host->pending = false;
        host->notify(host->context, slot->id, RUNE_VIEW_CLICKED, 0);
    }
    return true;
}

void CALLBACK focusChanged(HWINEVENTHOOK, DWORD, HWND target, LONG, LONG, DWORD, DWORD) {
    // Out-of-context events can arrive after a newer responder change.
    if (!target || target != GetFocus()) return;
    for (auto host = hosts; host; host = host->next) noteFocus(host, target);
}

void parkAll(RuneWinViewHost *host) {
    while (host->slots) rune_win_view_detach(host->slots, host);
    host->pending = false;
    host->armed = false;
    host->lastActive = 0;
}

LRESULT CALLBACK parentProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam,
                            UINT_PTR id, DWORD_PTR data) {
    auto host = reinterpret_cast<RuneWinViewHost *>(data);
    if (msg && msg == focusMessage()) {
        flushFocus(host);
        return 0;
    }
    if (msg == WM_KILLFOCUS && noteFocus(host, reinterpret_cast<HWND>(wParam))) return 0;
    if (msg == WM_SETFOCUS && !host->applying) host->lastActive = 0;
    if (msg == WM_DESTROY) parkAll(host);
    if (msg == WM_NCDESTROY) {
        host->window = nullptr;
        RemoveWindowSubclass(hwnd, parentProc, id);
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

} // namespace

RuneWinViewSlot *rune_win_view_create(uint64_t id, void *context, RuneWinViewEvent notify) {
    auto slot = new (std::nothrow) RuneWinViewSlot{id, context, notify};
    if (!slot) return nullptr;
    auto instance = GetModuleHandleW(nullptr);
    if (!ensureParking(instance)) { delete slot; return nullptr; }
    const DWORD style = WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS;
    slot->clip = CreateWindowExW(WS_EX_NOPARENTNOTIFY, clipClass, L"", style,
                                 0, 0, 0, 0, parking, nullptr, instance, nullptr);
    if (slot->clip) {
        slot->body = CreateWindowExW(0, bodyClass, L"", style | WS_VISIBLE,
                                     0, 0, 0, 0, slot->clip, nullptr, instance, nullptr);
    }
    if (!slot->body) {
        if (slot->clip) DestroyWindow(slot->clip);
        discardParkingIfUnused();
        delete slot;
        return nullptr;
    }
    ++slotCount;
    SetWindowLongPtrW(slot->body, 0, reinterpret_cast<LONG_PTR>(slot));
    SetWindowLongPtrW(slot->clip, 0, reinterpret_cast<LONG_PTR>(slot));
    return slot;
}

void rune_win_view_destroy(RuneWinViewSlot *slot) {
    if (!slot) return;
    slot->notify = nullptr;
    if (slot->host) rune_win_view_detach(slot, slot->host);
    if (live(slot->clip)) DestroyWindow(slot->clip);
    if (live(slot->body)) DestroyWindow(slot->body);
    delete slot;
    --slotCount;
    discardParkingIfUnused();
}

void *rune_win_view_handle(RuneWinViewSlot *slot) {
    return slot && live(slot->clip) && live(slot->body) ? slot->body : nullptr;
}

uintptr_t rune_win_view_clip(RuneWinViewSlot *slot) {
    return slot ? reinterpret_cast<uintptr_t>(slot->clip) : 0;
}

int32_t rune_win_view_occupied(RuneWinViewSlot *slot) {
    return slot && occupied(slot->body);
}

int32_t rune_win_view_attached(RuneWinViewSlot *slot, RuneWinViewHost *host) {
    return active(slot) && (!host || host == slot->host);
}

RuneWinViewHost *rune_win_views_create(void *parent, void *context, RuneWinViewEvent notify) {
    auto hwnd = static_cast<HWND>(parent);
    if (!live(hwnd) || !notify) return nullptr;
    auto host = new (std::nothrow) RuneWinViewHost{hwnd, context, notify};
    if (!host) return nullptr;
    if (!SetWindowSubclass(hwnd, parentProc, subclassID, reinterpret_cast<DWORD_PTR>(host))) {
        delete host;
        return nullptr;
    }
    auto style = GetWindowLongPtrW(hwnd, GWL_STYLE);
    if (!(style & WS_CLIPCHILDREN)) {
        SetWindowLongPtrW(hwnd, GWL_STYLE, style | WS_CLIPCHILDREN);
        host->addedClipChildren = true;
    }
    host->next = hosts;
    hosts = host;
    if (!focusHook) {
        focusHook = SetWinEventHook(EVENT_OBJECT_FOCUS, EVENT_OBJECT_FOCUS, nullptr, focusChanged,
                                    GetCurrentProcessId(), GetCurrentThreadId(), WINEVENT_OUTOFCONTEXT);
    }
    return host;
}

void rune_win_views_destroy(RuneWinViewHost *host) {
    if (!host) return;
    parkAll(host);
    auto owner = &hosts;
    while (*owner && *owner != host) owner = &(*owner)->next;
    if (*owner) *owner = host->next;
    if (!hosts && focusHook) {
        UnhookWinEvent(focusHook);
        focusHook = nullptr;
    }
    if (live(host->window)) {
        RemoveWindowSubclass(host->window, parentProc, subclassID);
        if (host->addedClipChildren) {
            auto style = GetWindowLongPtrW(host->window, GWL_STYLE);
            SetWindowLongPtrW(host->window, GWL_STYLE, style & ~static_cast<LONG_PTR>(WS_CLIPCHILDREN));
        }
    }
    delete host;
}

int32_t rune_win_view_attach(RuneWinViewSlot *slot, RuneWinViewHost *host) {
    if (!host || !live(host->window) || !rune_win_view_handle(slot)) return 0;
    if (slot->host == host && active(slot)) return 1;
    if (slot->host) rune_win_view_detach(slot, slot->host);
    SetParent(slot->clip, host->window);
    if (GetParent(slot->clip) != host->window) return 0;
    slot->host = host;
    slot->next = host->slots;
    host->slots = slot;
    return 1;
}

void rune_win_view_detach(RuneWinViewSlot *slot, RuneWinViewHost *host) {
    if (!host || !slot || slot->host != host) return;
    auto owner = &host->slots;
    while (*owner && *owner != slot) owner = &(*owner)->next;
    if (*owner) *owner = slot->next;
    slot->host = nullptr;
    slot->next = nullptr;
    if (live(slot->clip) && GetParent(slot->clip) == host->window) {
        bool focused = inside(slot->clip, GetFocus());
        ShowWindow(slot->clip, SW_HIDE);
        SetParent(slot->clip, parking);
        if (focused) rune_win_views_reclaim(host, 0, 1);
    }
}

void rune_win_view_set_enabled(RuneWinViewSlot *slot, int32_t enabled) {
    if (!active(slot)) return;
    bool reclaim = !enabled && inside(slot->clip, GetFocus());
    slot->enabled = enabled != 0;
    EnableWindow(slot->clip, enabled);
    auto oldStyle = GetWindowLongPtrW(slot->clip, GWL_EXSTYLE);
    auto transparent = static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
    auto style = enabled ? oldStyle & ~transparent : oldStyle | transparent;
    if (style != oldStyle) SetWindowLongPtrW(slot->clip, GWL_EXSTYLE, style);
    if (reclaim) rune_win_views_reclaim(slot->host, slot->id, 1);
}

void rune_win_view_set_inner(RuneWinViewSlot *slot, int32_t x, int32_t y, int32_t w, int32_t h) {
    if (!active(slot)) return;
    SetWindowPos(slot->body, nullptr, x, y, w, h, placementFlags | SWP_NOZORDER);
    resizeChildren(slot->body);
}

int32_t rune_win_view_set_region(RuneWinViewSlot *slot, int32_t right, int32_t bottom, int32_t ellipse) {
    if (!active(slot)) return 0;
    HRGN region = ellipse > 0 ? CreateRoundRectRgn(0, 0, right, bottom, ellipse, ellipse) : nullptr;
    if (ellipse > 0 && !region) return 0;
    if (SetWindowRgn(slot->body, region, TRUE)) return 1;
    if (region) DeleteObject(region);
    return 0;
}

size_t rune_win_views_order(RuneWinViewHost *host, uintptr_t *values, size_t capacity) {
    if (!host || !values || !live(host->window)) return 0;
    size_t count = 0;
    HWND hwnd = GetWindow(host->window, GW_CHILD);
    while (hwnd && count < capacity) {
        values[count++] = reinterpret_cast<uintptr_t>(hwnd);
        hwnd = GetWindow(hwnd, GW_HWNDNEXT);
    }
    return count;
}

int32_t rune_win_views_place(RuneWinViewHost *host, const RuneWinViewPosition *ops, size_t count, int32_t reorder) {
    if (!host || !live(host->window) || (!ops && count) || count > INT_MAX) return 0;
    if (!count) return 1;
    auto place = [&](HDWP *group) {
        HWND above = HWND_TOP;
        for (size_t i = count; i != 0; --i) {
            const auto &op = ops[i - 1];
            if (!rune_win_view_attached(op.slot, host)) continue;
            HWND clip = op.slot->clip;
            UINT flags = placementFlags;
            if (!reorder) flags |= SWP_NOZORDER;
            if (op.show) flags |= SWP_SHOWWINDOW;
            if (!op.move) flags |= SWP_NOMOVE | SWP_NOSIZE;
            if (op.move || op.show || reorder) {
                if (group) {
                    *group = DeferWindowPos(*group, clip, above, op.x, op.y, op.width, op.height, flags);
                    if (!*group) return false;
                } else if (!SetWindowPos(clip, above, op.x, op.y, op.width, op.height, flags)) return false;
            }
            above = clip;
        }
        return true;
    };
    HDWP group = BeginDeferWindowPos(static_cast<int>(count));
    if (group && place(&group) && EndDeferWindowPos(group)) return 1;
    return place(nullptr);
}

void rune_win_views_enter(RuneWinViewHost *host, uint64_t id, int32_t backward, uint64_t sequence) {
    if (!host) return;
    if (!live(host->window)) {
        host->notify(host->context, id, RUNE_VIEW_REFUSED, sequence);
        return;
    }
    host->enter = true;
    host->view = id;
    host->backward = backward != 0;
    host->sequence = sequence;
    arm(host);
}

void rune_win_views_reclaim(RuneWinViewHost *host, uint64_t id, int32_t if_idle) {
    if (!host || !live(host->window)) return;
    if (if_idle && host->pending && host->enter) return;
    host->enter = false;
    host->view = id;
    arm(host);
}

int32_t rune_win_views_focused(RuneWinViewHost *host) {
    return host && focusedSlot(host, GetFocus()) != nullptr;
}
#endif
