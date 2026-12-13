#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.ui.viewmanagement.h>
#include <atomic>
#include <cmath>
#include <new>
#include <type_traits>
#include "CRuneWin32.h"
#include "WinRTAnchor.hpp"

namespace {
using namespace ABI::Windows::UI::ViewManagement;
using Handler = ABI::Windows::Foundation::ITypedEventHandler<UISettings *, IInspectable *>;

struct WindowsAnchorAPI {
    bool acquireMTA(std::uintptr_t &cookie) {
        CO_MTA_USAGE_COOKIE token = nullptr;
        HRESULT hr = CoIncrementMTAUsage(&token);
        if (FAILED(hr)) return false;
        cookie = reinterpret_cast<std::uintptr_t>(token);
        return true;
    }

    HMODULE loadSystem(const wchar_t *name) {
        return LoadLibraryExW(name, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    }

    bool pin(HMODULE module) {
        HMODULE pinned = nullptr;
        return GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                                  reinterpret_cast<LPCWSTR>(module), &pinned) && pinned;
    }
};

// UISettings is agile. Cache only successful activations so callers can
// recover if an early activation attempt failed. Pin the WinRT modules
// before any COM apartment can be unwound.
IInspectable *sharedSettings() {
    static std::atomic<IInspectable *> current{nullptr};
    IInspectable *active = current.load();
    if (active) return active;
    constexpr wchar_t name[] = L"Windows.UI.ViewManagement.UISettings";
    HSTRING key = nullptr;
    if (FAILED(WindowsCreateString(name, ARRAYSIZE(name) - 1, &key))) return nullptr;
    IInspectable *instance = nullptr;
    HRESULT result = RoActivateInstance(key, &instance);
    WindowsDeleteString(key);
    if (FAILED(result) || !instance) return nullptr;
    if (current.compare_exchange_strong(active, instance)) return instance;
    instance->Release();
    return active;
}

struct Window {
    HWND hwnd;
    Window *next;
};

SRWLOCK windowsLock = SRWLOCK_INIT;
Window *windows = nullptr;
std::atomic<bool> watchStarted{false};

void notifyWindows() {
    AcquireSRWLockShared(&windowsLock);
    for (auto *w = windows; w; w = w->next)
        PostMessageW(w->hwnd, WM_SETTINGCHANGE, 0, 0);
    ReleaseSRWLockShared(&windowsLock);
}

// Text and color notifications use IInspectable. The scrollbar event
// carries a different argument type. Derive both signatures from the SDK.
template<class Method> struct Parameters;
template<class Class, class Result, class A, class B>
struct Parameters<Result (STDMETHODCALLTYPE Class::*)(A, B)> {
    using First = A;
    using Second = B;
};

template<class Event> class ChangeListener final : public Event {
    using Signature = Parameters<decltype(&Event::Invoke)>;
    std::atomic<ULONG> refs{1};
public:
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (id != __uuidof(IUnknown) && id != __uuidof(Event) && id != __uuidof(IAgileObject))
            return E_NOINTERFACE;
        *out = static_cast<Event *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = --refs;
        if (!n) delete this;
        return n;
    }
    HRESULT STDMETHODCALLTYPE Invoke(typename Signature::First, typename Signature::Second) override {
        // WinRT can deliver on another thread. Only dereference window
        // state in the host WndProc, never in this callback.
        notifyWindows();
        return S_OK;
    }
};

#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
using BarsHandler = typename std::remove_pointer<
    Parameters<decltype(&IUISettings5::add_AutoHideScrollBarsChanged)>::First
>::type;
#endif

// An application can already own either apartment model. In that case
// RPC_E_CHANGED_MODE leaves the existing apartment in force.
class Observer final {
    ChangeListener<Handler> *listener = nullptr;
    bool uninitialize = false;
    IUISettings2 *text = nullptr;
    IUISettings3 *colors = nullptr;
#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
    IUISettings5 *bars = nullptr;
    ChangeListener<BarsHandler> *barListener = nullptr;
    EventRegistrationToken scrollToken{};
    bool followsBars = false;
#endif
    EventRegistrationToken textToken{}, colorToken{};
    bool followsText = false, followsColors = false;

public:
    bool start(bool subscribe) {
        rune_win_anchor_report();
        HRESULT apartment = RoInitialize(subscribe ? RO_INIT_MULTITHREADED : RO_INIT_SINGLETHREADED);
        if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) return false;
        uninitialize = SUCCEEDED(apartment);

        IInspectable *instance = sharedSettings();
        if (!instance) return false;
        instance->QueryInterface(IID_PPV_ARGS(&text));
        instance->QueryInterface(IID_PPV_ARGS(&colors));
#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
        instance->QueryInterface(IID_PPV_ARGS(&bars));
#endif
        if (!subscribe) return text || colors;
        listener = new (std::nothrow) ChangeListener<Handler>;
        if (!listener) return false;
        followsText = text && SUCCEEDED(text->add_TextScaleFactorChanged(listener, &textToken));
        followsColors = colors && SUCCEEDED(colors->add_ColorValuesChanged(listener, &colorToken));
#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
        if (bars) barListener = new (std::nothrow) ChangeListener<BarsHandler>;
        followsBars = barListener && SUCCEEDED(bars->add_AutoHideScrollBarsChanged(barListener, &scrollToken));
        if (followsBars) return true;
#endif
        return followsText || followsColors;
    }

    void leaveApartment() {
        if (uninitialize) {
            uninitialize = false;
            RoUninitialize();
        }
    }

    void stop() {
        if (followsText) text->remove_TextScaleFactorChanged(textToken);
        if (followsColors) colors->remove_ColorValuesChanged(colorToken);
#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
        if (followsBars) bars->remove_AutoHideScrollBarsChanged(scrollToken);
        if (barListener) barListener->Release();
        if (bars) bars->Release();
#endif
        if (listener) listener->Release();
        if (text) text->Release();
        if (colors) colors->Release();
        leaveApartment();
        delete this;
    }

    double value() const {
        double scale = 0;
        return text && SUCCEEDED(text->get_TextScaleFactor(&scale)) && std::isfinite(scale) && scale > 0 ? scale : 0;
    }

    bool accent(uint32_t *light, uint32_t *dark, uint32_t *selection, int *autoHide) const {
#ifdef ____x_ABI_CWindows_CUI_CViewManagement_CIUISettings5_INTERFACE_DEFINED__
        boolean hides = FALSE;
        if (bars && SUCCEEDED(bars->get_AutoHideScrollBars(&hides))) *autoHide = hides != FALSE;
#else
        (void)autoHide;
#endif
        ABI::Windows::UI::Color a{}, b{};
        if (!colors || FAILED(colors->GetColorValue(UIColorType_AccentDark1, &a))
            || FAILED(colors->GetColorValue(UIColorType_AccentLight2, &b))) return false;
        auto pack = [](ABI::Windows::UI::Color color) {
            return uint32_t(color.R) | (uint32_t(color.G) << 8) |
                   (uint32_t(color.B) << 16) | (uint32_t(color.A) << 24);
        };
        *light = pack(a);
        *dark = pack(b);
        *selection = GetSysColor(COLOR_HIGHLIGHT);
        return true;
    }


};

// Keep the successful watcher for the lifetime of the shared WinRT
// service. Only the set of active windows grows and shrinks.
DWORD WINAPI startWatch(void *) {
    auto *observer = new (std::nothrow) Observer;
    if (observer && observer->start(true)) {
        observer->leaveApartment();
        // The subscriptions hold references to their callbacks.
        return 0;
    }
    if (observer) observer->stop();
    watchStarted.store(false);
    return 0;
}
}

extern "C" RuneWinRTAnchor rune_win_anchor_report(void) {
    static rune_windows::WinRTAnchor anchor;
    WindowsAnchorAPI platform;
    auto report = anchor.ensure(platform);
    return {report.cookie, report.anchored, static_cast<int>(report.appCore), static_cast<int>(report.ui)};
}

extern "C" void *rune_win_follow_settings(void *window) {
    auto *entry = new (std::nothrow) Window{static_cast<HWND>(window), nullptr};
    if (!entry) return nullptr;
    AcquireSRWLockExclusive(&windowsLock);
    entry->next = windows;
    windows = entry;
    ReleaseSRWLockExclusive(&windowsLock);
    if (!watchStarted.exchange(true) && !QueueUserWorkItem(startWatch, nullptr, WT_EXECUTEDEFAULT))
        watchStarted.store(false);
    return entry;
}

extern "C" void rune_win_unfollow_settings(void *context) {
    if (!context) return;
    auto *entry = static_cast<Window *>(context);
    AcquireSRWLockExclusive(&windowsLock);
    Window **slot = &windows;
    while (*slot && *slot != entry) slot = &(*slot)->next;
    if (*slot) *slot = entry->next;
    ReleaseSRWLockExclusive(&windowsLock);
    delete entry;
}

extern "C" int rune_win_ui_colors(uint32_t *light, uint32_t *dark, uint32_t *selection, int *autoHide) {
    if (!light || !dark || !selection || !autoHide) return 0;
    *autoHide = -1;
    auto *reader = new (std::nothrow) Observer;
    if (!reader) return 0;
    bool valid = reader->start(false) && reader->accent(light, dark, selection, autoHide);
    reader->stop();
    return valid;
}

extern "C" double rune_win_ui_text_scale(void) {
    auto *reader = new (std::nothrow) Observer;
    if (!reader) return 0;
    double scale = reader->start(false) ? reader->value() : 0;
    reader->stop();
    return scale;
}
#endif
