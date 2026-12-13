#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <shellapi.h>
#include <algorithm>
#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#include "RuneWinShellItems.h"
#include "TrayState.hpp"
#include "WinIcon.h"

using namespace rune_tray;

namespace {
constexpr UINT trayEvent = WM_APP + 1, trayUpdate = WM_APP + 2, trayClose = WM_APP + 3, trayReopen = WM_APP + 4;
constexpr UINT iconID = 1;
const wchar_t trayClass[] = L"RuneSwift.Tray";
std::mutex liveLock;
std::vector<HWND> liveWindows;
struct Item {
    bool action, enabled;
    UINT flags;
    std::wstring id, label;
    UINT depth = 0;
    bool heading = false;
};
const wchar_t *wide(const uint16_t *s) { return reinterpret_cast<const wchar_t *>(s); }

HICON makeIcon(const uint8_t *rgba, uint32_t w, uint32_t h) {
    if (!rgba) return CopyIcon(LoadIconW(nullptr, MAKEINTRESOURCEW(32512)));
    return rune_win_icon_rgba(rgba, w, h);
}

NOTIFYICONDATAW iconData(HWND hwnd) {
    NOTIFYICONDATAW data = {};
    data.cbSize = sizeof(data);
    data.hWnd = hwnd;
    data.uID = iconID;
    return data;
}
}

struct TrayImage {
    explicit TrayImage(HICON value) : handle(value) {}
    const HICON handle;
    ~TrayImage() { DestroyIcon(handle); }
};

struct RuneWinTraySpec {
    std::wstring tooltip;
    std::vector<Item> menu;
    std::shared_ptr<TrayImage> icon;
    bool menuOnPrimary = false;
    RuneWinTrayStatus status = nullptr;
};

struct RuneWinTray {
    std::atomic<int> refs{2};  // Application handle and worker; close is allowed in an event callback.
    std::atomic<bool> closing{false}, registered{false};
    MenuPhase phase;
    std::mutex lock;
    std::shared_ptr<RuneWinTraySpec> model;
    HWND window = nullptr;
    HANDLE ready = nullptr, worker = nullptr;
    DWORD thread = 0, error = ERROR_SUCCESS;
    UINT taskbarCreated = 0;
    void *context;
    RuneWinTrayEvent event;
    RuneWinTrayRelease release;

    void drop() { if (--refs == 0) delete this; }
    ~RuneWinTray() {
        if (worker) CloseHandle(worker);
        if (ready) CloseHandle(ready);
        release(context);
    }
    std::shared_ptr<RuneWinTraySpec> snapshot() {
        std::lock_guard<std::mutex> guard(lock);
        return model;
    }
    BOOL notify(HWND hwnd, DWORD command) {
        auto current = snapshot();
        auto data = iconData(hwnd);
        data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        data.hIcon = current->icon->handle;
        data.uCallbackMessage = trayEvent;
        size_t count = std::min(current->tooltip.size(), sizeof(data.szTip) / sizeof(wchar_t) - 1);
        if (count && IS_HIGH_SURROGATE(current->tooltip[count - 1])) --count;
        current->tooltip.copy(data.szTip, count);
        return Shell_NotifyIconW(command, &data);
    }

    void setRegistered(bool shown) {
        if (registered.exchange(shown) == shown || closing) return;
        auto current = snapshot();
        if (current->status) current->status(context, shown);
    }

    static HMENU build(const std::vector<Item> &items, size_t &cursor, UINT depth) {
        HMENU menu = CreatePopupMenu();
        if (!menu) return nullptr;
        while (cursor < items.size() && items[cursor].depth == depth) {
            const auto &item = items[cursor++];
            BOOL appended;
            if (item.heading) {
                HMENU branch = depth < 16 ? build(items, cursor, depth + 1) : CreatePopupMenu();
                appended = branch && AppendMenuW(menu, MF_POPUP | item.flags,
                    reinterpret_cast<UINT_PTR>(branch), item.label.c_str());
                if (!appended && branch) DestroyMenu(branch);
            } else if (item.action) {
                appended = AppendMenuW(menu, item.flags, cursor, item.label.c_str());
            } else {
                appended = AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
            }
            if (!appended) { DestroyMenu(menu); return nullptr; }
        }
        return menu;
    }

    static void cancel(HWND hwnd) {
        if (!EndMenu()) SendMessageW(hwnd, WM_CANCELMODE, 0, 0);
    }

    void pick(HWND hwnd, Anchor anchor) {
        switch (phase.request(anchor)) {
        case Open::CancelActive: cancel(hwnd); return;
        case Open::Coalesced: return;
        case Open::Start: break;
        }
        auto before = snapshot();
        if (before->status) before->status(context, 2);
        auto current = snapshot();  // IDs belong to the menu that was actually opened.
        if (closing || current->menu.empty()) { phase.abortPrepare(); return; }
        size_t cursor = 0;
        HMENU menu = build(current->menu, cursor, 0);
        if (!menu) { phase.abortPrepare(); return; }
        if (!phase.beginTracking()) { DestroyMenu(menu); return; }
        POINT point = {};
        if (phase.anchor == Anchor::IconOrCursor || !GetCursorPos(&point)) {
            int32_t rect[4];
            if (rune_win_tray_rect(this, rect)) {
                point = {rect[0] + rect[2] / 2, rect[1] + rect[3] / 2};
            } else {
                GetCursorPos(&point);
            }
        }
        DWORD layout = 0;
        GetProcessDefaultLayout(&layout);
        SetForegroundWindow(hwnd);
        UINT flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON;
        if (layout & LAYOUT_RTL) flags |= TPM_LAYOUTRTL | TPM_RIGHTALIGN;
        UINT picked = TrackPopupMenu(menu, flags, point.x, point.y, 0, hwnd, nullptr);
        DestroyMenu(menu);
        PostMessageW(hwnd, WM_NULL, 0, 0);
        switch (phase.finish()) {
        case Finish::Discard: return;
        case Finish::DiscardAndPostReopen:
            if (!PostMessageW(hwnd, trayReopen, 0, 0)) phase.takeReopen();
            return;
        case Finish::AcceptCommand: break;
        }
        if (picked && picked <= current->menu.size() && !closing) {
            const Item &item = current->menu[picked - 1];
            if (item.action && item.enabled) event(context, reinterpret_cast<const uint16_t *>(item.id.c_str()));
        }
    }
};

namespace {
LRESULT CALLBACK trayProc(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    if (message == WM_NCCREATE) {
        auto *create = reinterpret_cast<CREATESTRUCTW *>(l);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto *tray = reinterpret_cast<RuneWinTray *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (!tray) return DefWindowProcW(hwnd, message, w, l);
    if (message == trayEvent && !tray->closing) {
        auto action = classify(w, iconID, l);
        if (action.kind == Callback::Primary) {
            auto current = tray->snapshot();
            if (current->menuOnPrimary && !current->menu.empty()) tray->pick(hwnd, action.anchor);
            else tray->event(tray->context, nullptr);
        } else if (action.kind == Callback::Context) {
            tray->pick(hwnd, action.anchor);
        }
        return 0;
    }
    if (message == trayReopen) {
        if (!tray->closing && tray->phase.takeReopen()) tray->pick(hwnd, tray->phase.anchor);
        return 0;
    }
    if (message == trayUpdate) {
        if (!tray->closing) {
            if (tray->registered) tray->notify(hwnd, NIM_MODIFY);
            else tray->setRegistered(tray->notify(hwnd, NIM_ADD) != 0);
        }
        return 0;
    }
    if (tray->taskbarCreated && message == tray->taskbarCreated && !tray->closing) {
        // Explorer also broadcasts this on a primary-DPI change, without dropping the old ID.
        auto old = iconData(hwnd);
        Shell_NotifyIconW(NIM_DELETE, &old);
        tray->setRegistered(tray->notify(hwnd, NIM_ADD) != 0);
        return 0;
    }
    if (message == trayClose) {
        tray->phase.phase = Phase::Closing;
        tray->cancel(hwnd);  // Can arrive in the popup's nested message loop.
        DestroyWindow(hwnd);
        return 0;
    }
    if (message == WM_DESTROY) {
        auto data = iconData(hwnd);
        Shell_NotifyIconW(NIM_DELETE, &data);
        PostQuitMessage(0);
        return 0;
    }
    if (message == WM_NCDESTROY) {
        {
            std::lock_guard<std::mutex> guard(tray->lock);
            tray->window = nullptr;
        }
        {
            std::lock_guard<std::mutex> guard(liveLock);
            liveWindows.erase(std::remove(liveWindows.begin(), liveWindows.end(), hwnd), liveWindows.end());
        }
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
    }
    return DefWindowProcW(hwnd, message, w, l);
}

DWORD WINAPI trayThread(void *arg) {
    auto *tray = static_cast<RuneWinTray *>(arg);
    HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSW cls = {};
    cls.lpfnWndProc = trayProc;
    cls.hInstance = instance;
    cls.lpszClassName = trayClass;
    HWND hwnd = nullptr;
    if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) tray->error = GetLastError();
    else {
        tray->taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
        // A hidden top-level window receives Explorer's TaskbarCreated broadcasts.
        hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, trayClass, nullptr, WS_POPUP,
                               0, 0, 0, 0, nullptr, nullptr, instance, tray);
        if (!hwnd) tray->error = GetLastError();
        else if (tray->notify(hwnd, NIM_ADD)) tray->registered = true;
        else if (!tray->taskbarCreated) {
            tray->error = GetLastError();
            if (!tray->error) tray->error = ERROR_NOT_READY;
            DestroyWindow(hwnd);
            hwnd = nullptr;
        }
    }
    if (hwnd) {
        tray->window = hwnd;
        std::lock_guard<std::mutex> guard(liveLock);
        liveWindows.push_back(hwnd);
    }
    SetEvent(tray->ready);
    if (hwnd) {
        MSG msg;
        while (GetMessageW(&msg, nullptr, 0, 0) > 0) { TranslateMessage(&msg); DispatchMessageW(&msg); }
        if (IsWindow(hwnd)) DestroyWindow(hwnd);
    }
    tray->drop();
    return 0;
}
}

RuneWinTraySpec *rune_win_tray_spec(const uint16_t *tip, const uint8_t *rgba, uint32_t w, uint32_t h) {
    HICON icon = makeIcon(rgba, w, h);
    if (!icon) return nullptr;
    auto *result = rune_win_tray_spec_keeping_icon(tip);
    result->icon = std::make_shared<TrayImage>(icon);
    return result;
}

RuneWinTraySpec *rune_win_tray_spec_keeping_icon(const uint16_t *tip) {
    auto *result = new RuneWinTraySpec;
    result->tooltip = wide(tip);
    return result;
}

void rune_win_tray_item(RuneWinTraySpec *spec, const uint16_t *id, const uint16_t *label, int enabled) {
    UINT flags = MF_STRING | (enabled ? MF_ENABLED : MF_GRAYED);
    spec->menu.push_back({id != nullptr, enabled != 0, flags, id ? wide(id) : L"", label ? wide(label) : L""});
}

void rune_win_tray_item_with_flags(RuneWinTraySpec *spec, const uint16_t *id, const uint16_t *label,
                                   int enabled, uint32_t flags) {
    spec->menu.push_back({id != nullptr, enabled != 0, static_cast<UINT>(flags), id ? wide(id) : L"",
                          label ? wide(label) : L""});
}

void rune_win_tray_options(RuneWinTraySpec *spec, int menu_on_primary, RuneWinTrayStatus status) {
    spec->menuOnPrimary = menu_on_primary != 0;
    spec->status = status;
}

void rune_win_tray_target_size(uint32_t *width, uint32_t *height) {
    *width = static_cast<uint32_t>(std::max(1, GetSystemMetrics(SM_CXSMICON)));
    *height = static_cast<uint32_t>(std::max(1, GetSystemMetrics(SM_CYSMICON)));
}

void rune_win_tray_node(RuneWinTraySpec *spec, uint32_t depth, const uint16_t *id, const uint16_t *label,
                        int enabled, uint32_t flags) {
    if (depth > 16) return;
    spec->menu.push_back({id != nullptr, enabled != 0, static_cast<UINT>(flags), id ? wide(id) : L"",
                          label ? wide(label) : L"", depth, !id && label});
}

int rune_win_tray_host_shown(RuneWinTray *tray) { return tray->registered; }

int rune_win_tray_rect(RuneWinTray *tray, int32_t *xywh) {
    NOTIFYICONIDENTIFIER icon{};
    icon.cbSize = sizeof(icon);
    icon.uID = iconID;
    {
        std::lock_guard<std::mutex> guard(tray->lock);
        icon.hWnd = tray->window;
    }
    RECT r{};
    if (!icon.hWnd || FAILED(Shell_NotifyIconGetRect(&icon, &r))) return 0;
    int64_t w = static_cast<int64_t>(r.right) - r.left, h = static_cast<int64_t>(r.bottom) - r.top;
    if (w <= 0 || h <= 0 || w > INT32_MAX || h > INT32_MAX) return 0;
    xywh[0] = r.left; xywh[1] = r.top;
    xywh[2] = static_cast<int32_t>(w); xywh[3] = static_cast<int32_t>(h);
    return 1;
}

RuneWinTray *rune_win_tray_open(RuneWinTraySpec *spec, void *context, RuneWinTrayEvent event,
                                RuneWinTrayRelease release, uint32_t *error) {
    if (!spec || !spec->icon) {
        *error = ERROR_INVALID_PARAMETER;
        delete spec;
        release(context);
        return nullptr;
    }
    auto *tray = new RuneWinTray;
    tray->model.reset(spec);
    tray->context = context;
    tray->release = release;
    tray->event = event;
    tray->ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (tray->ready) tray->worker = CreateThread(nullptr, 0, trayThread, tray, 0, &tray->thread);
    if (!tray->worker) {
        *error = GetLastError();
        delete tray;
        return nullptr;
    }
    WaitForSingleObject(tray->ready, INFINITE);
    *error = tray->error;
    if (*error) { WaitForSingleObject(tray->worker, INFINITE); tray->drop(); return nullptr; }
    return tray;
}

void rune_win_tray_update(RuneWinTray *tray, RuneWinTraySpec *spec) {
    std::lock_guard<std::mutex> guard(tray->lock);
    if (!spec->icon) spec->icon = tray->model->icon;
    tray->model.reset(spec);
    if (tray->window) PostMessageW(tray->window, trayUpdate, 0, 0);
}

void rune_win_tray_close(RuneWinTray *tray) {
    tray->closing = true;
    {
        std::lock_guard<std::mutex> guard(tray->lock);
        if (tray->window) PostMessageW(tray->window, trayClose, 0, 0);
    }
    if (GetCurrentThreadId() != tray->thread) WaitForSingleObject(tray->worker, INFINITE);
    tray->drop();
}

void rune_win_trays_remove_all() {
    std::lock_guard<std::mutex> guard(liveLock);
    for (HWND hwnd : liveWindows) {
        auto data = iconData(hwnd);
        Shell_NotifyIconW(NIM_DELETE, &data);
    }
}
#endif
