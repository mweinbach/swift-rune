#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shobjidl.h>
#include <new>
#include "RuneWinInputPane.h"
#include "InputPaneState.hpp"

namespace {
using namespace rune_input_pane;

// Stable OS interface identifiers. Some MinGW import libraries do not export
// the corresponding symbolic constants even when the interfaces are present.
constexpr GUID frameworkPane{0xd5120aa3,0x46ba,0x44c5,{0x82,0x2d,0xca,0x80,0x92,0xc1,0xfc,0x72}};
constexpr GUID paneIID{0x5752238b,0x24f0,0x495a,{0x82,0xf1,0x2f,0xd5,0x93,0x05,0x67,0x96}};
constexpr GUID handlerIID{0x226c537b,0x1e76,0x4d9e,{0xa7,0x60,0x33,0xdb,0x29,0x92,0x2f,0x18}};
constexpr GUID uiHostNoLaunch{0x4ce576fa,0x83dc,0x4f88,{0x95,0x1c,0x9d,0x07,0x82,0xb4,0xe3,0x76}};
constexpr GUID invocationIID{0x37c994e7,0x432b,0x4834,{0xa2,0xf7,0xdc,0xe1,0xf1,0x3b,0x83,0x4b}};

struct TipInvocation : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE Toggle(HWND hwnd) = 0;
};

Rect screenRect(RECT r) { return {r.left, r.top, r.right, r.bottom}; }

Rect geometry(HWND hwnd, float &scaleFactor) {
    using DpiForWindow = UINT (WINAPI *)(HWND);
    static auto dpi = reinterpret_cast<DpiForWindow>(
        GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
    scaleFactor = scale(dpi ? dpi(hwnd) : 0, scaleFactor);
    RECT r{};
    if (!GetClientRect(hwnd, &r) || IsIconic(hwnd)) return {};
    POINT a{r.left, r.top}, b{r.right, r.bottom};
    if (!ClientToScreen(hwnd, &a) || !ClientToScreen(hwnd, &b)) return {};
    return Rect::corners(a.x, a.y, b.x, b.y);
}

// No reference back to the owning slot. A late shell callback after Unadvise
// sees a detached HWND and cannot deliver to a reused handle.
class Handler final : public IFrameworkInputPaneHandler {
    LONG references{1};
    DWORD thread{GetCurrentThreadId()};
public:
    HWND hwnd{};
    State state{};
    bool pending{};

    explicit Handler(HWND window) : hwnd(window) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) noexcept override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != handlerIID) return E_NOINTERFACE;
        *out = static_cast<IFrameworkInputPaneHandler *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() noexcept override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() noexcept override {
        const auto count = InterlockedDecrement(&references);
        if (!count) delete this;
        return count;
    }
    void wake() noexcept {
        pending = true;
        if (hwnd && IsWindow(hwnd))
            RedrawWindow(hwnd, nullptr, nullptr, RDW_INTERNALPAINT | RDW_NOCHILDREN);
    }
    HRESULT STDMETHODCALLTYPE Showing(RECT *rect, BOOL) noexcept override {
        if (thread == GetCurrentThreadId() && hwnd) {
            state.showing(rect ? screenRect(*rect) : Rect{});
            wake();
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Hiding(BOOL) noexcept override {
        if (thread == GetCurrentThreadId() && hwnd) {
            state.hiding();
            wake();
        }
        return S_OK;
    }
};
} // namespace

// All fields are STA-bound. A COM call can pump window messages and reenter
// close(). Keep the apartment and object alive until the last call returns.
struct RuneWinInputPane {
    unsigned pins{1};
    Handler *handler{};
    IFrameworkInputPane *provider{};
    bool advised{};
    DWORD cookie{};
    struct Pin {
        RuneWinInputPane *owner;
        explicit Pin(RuneWinInputPane *pane) : owner(pane) { ++owner->pins; }
        ~Pin() { owner->release(); }
    };
    void release() {
        if (--pins) return;
        if (handler) handler->hwnd = nullptr;
        if (advised) provider->Unadvise(cookie);
        if (provider) provider->Release();
        if (handler) handler->Release();
        delete this;
        CoUninitialize();
    }
    bool subscribe(HWND window) {
        handler = new (std::nothrow) Handler(window);
        if (!handler || FAILED(provider->AdviseWithHWND(window, handler, &cookie))) return false;
        advised = true;
        RECT rect{};
        if (SUCCEEDED(provider->Location(&rect)) && !screenRect(rect).empty())
            handler->Showing(&rect, FALSE);
        return true;
    }
};

extern "C" RuneWinInputPane *rune_win_input_pane_open(void *raw) {
    HWND window = static_cast<HWND>(raw);
    if (!window || GetWindowThreadProcessId(window, nullptr) != GetCurrentThreadId()) return nullptr;
    // S_OK and S_FALSE both require uninitialization. An MTA owner keeps its
    // original apartment and simply has no FrameworkInputPane integration.
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE))) return nullptr;
    auto *slot = new (std::nothrow) RuneWinInputPane;
    if (!slot) { CoUninitialize(); return nullptr; }
    if (FAILED(CoCreateInstance(frameworkPane, nullptr, CLSCTX_INPROC_SERVER, paneIID,
                                reinterpret_cast<void **>(&slot->provider))) ||
        !slot->provider || !slot->subscribe(window)) {
        slot->release();
        return nullptr;
    }
    return slot;
}

extern "C" void rune_win_input_pane_close(RuneWinInputPane *slot) {
    if (!slot || !slot->handler->hwnd) return;
    slot->handler->hwnd = nullptr;
    slot->handler->state.hiding();
    slot->release();
}

extern "C" int32_t rune_win_input_pane_take_wake(RuneWinInputPane *slot) {
    if (!slot) return 0;
    const bool pending = slot->handler->pending;
    slot->handler->pending = false;
    return pending;
}

extern "C" float rune_win_input_pane_inset(RuneWinInputPane *slot, float fallback) {
    if (!slot) return 0;
    auto &h = *slot->handler;
    h.pending = false;
    if (!h.hwnd || h.state.pane.empty()) return h.state.inset = 0;
    const Rect client = geometry(h.hwnd, fallback);
    return h.state.inset = overlap(client, h.state.pane, fallback);
}

extern "C" float rune_win_input_pane_focus(RuneWinInputPane *slot, int32_t focused,
                                           int32_t editable, int32_t tap, float fallback) {
    if (!slot || !slot->handler->hwnd) return -1;
    RuneWinInputPane::Pin pin(slot);
    auto &h = *slot->handler;
    Rect live{}, client{};
    bool valid = false;
    if (h.state.needsLocation(focused, editable, tap)) {
        RECT r{};
        valid = SUCCEEDED(slot->provider->Location(&r));
        if (!h.hwnd) return -1;
        if (valid) {
            live = screenRect(r);
            if (!live.empty()) client = geometry(h.hwnd, fallback);
        }
    }
    const float previous = h.state.inset;
    const bool toggle = h.state.sync(focused, editable, tap, valid ? &live : nullptr, client, fallback);
    const float updated = previous != h.state.inset ? h.state.inset : -1;
    if (toggle) {
        TipInvocation *tip = nullptr;
        bool ok = SUCCEEDED(CoCreateInstance(uiHostNoLaunch, nullptr,
            CLSCTX_INPROC_HANDLER | CLSCTX_LOCAL_SERVER, invocationIID,
            reinterpret_cast<void **>(&tip))) && tip;
        if (ok) ok = h.hwnd && SUCCEEDED(tip->Toggle(h.hwnd));
        if (tip) tip->Release();
        if (!ok) h.state.toggleFailed();
    }
    return h.hwnd ? updated : -1;
}

extern "C" void rune_win_input_pane_hardware_key(RuneWinInputPane *slot) {
    if (slot) slot->handler->state.hardwareKey();
}

extern "C" void rune_win_input_pane_tablet_mode(RuneWinInputPane *slot) {
    if (slot) slot->handler->state.tabletMode();
}
#endif
