#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <directmanipulation.h>
#include <new>
#include "Touchpad.h"
#include "WindowRedraw.h"

static_assert(PT_TOUCHPAD == 5, "Precision Touchpad pointer type");
static_assert(DIRECTMANIPULATION_RUNNING == 3 && DIRECTMANIPULATION_INERTIA == 4 &&
              DIRECTMANIPULATION_READY == 5 && DIRECTMANIPULATION_SUSPENDED == 6,
              "Win32DirectManipulation.Status");
static_assert(DIRECTMANIPULATION_INTERACTION_BEGIN == 0 && DIRECTMANIPULATION_INTERACTION_END == 100,
              "Win32DirectManipulation.Interaction");

// All viewport operations and Swift callbacks stay in the window's STA.
// The event subscription holds a COM reference. Close disconnects Swift
// immediately, then breaks the subscription before releasing our reference.
struct RuneTouchpad final : IDirectManipulationViewportEventHandler, IDirectManipulationInteractionEventHandler {
    HWND hwnd;
    DWORD thread = GetCurrentThreadId();
    void *context;
    RuneWinTouchpadNotify notify;
    IDirectManipulationManager *manager = nullptr;
    IDirectManipulationUpdateManager *updates = nullptr;
    IDirectManipulationViewport *viewport = nullptr;
    IDirectManipulationContent *content = nullptr;
    RECT size = {};
    DWORD cookie = 0;
    bool subscribed = false, activated = false, enabled = false;
    LONG references = 1;
    unsigned calls = 0;

    RuneTouchpad(HWND hwnd, void *context, RuneWinTouchpadNotify notify)
        : hwnd(hwnd), context(context), notify(notify) {}

    // A COM call may synchronously dispatch WM_NCDESTROY. Delay teardown
    // until the outermost caller has finished using the viewport.
    struct Call {
        RuneTouchpad *pad;
        explicit Call(RuneTouchpad *pad) : pad(pad) { ++pad->calls; }
        ~Call() { if (!--pad->calls && !pad->context) pad->shutdown(); }
        Call(const Call &) = delete;
        Call &operator=(const Call &) = delete;
    };

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **result) override {
        if (!result) return E_POINTER;
        if (iid == __uuidof(IUnknown) || iid == __uuidof(IDirectManipulationViewportEventHandler)) {
            *result = static_cast<IDirectManipulationViewportEventHandler *>(this);
        } else if (iid == __uuidof(IDirectManipulationInteractionEventHandler)) {
            *result = static_cast<IDirectManipulationInteractionEventHandler *>(this);
        } else {
            *result = nullptr;
            return E_NOINTERFACE;
        }
        AddRef();
        return S_OK;
    }

    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG remaining = InterlockedDecrement(&references);
        if (!remaining) delete this;
        return remaining;
    }

    bool connected() const { return GetCurrentThreadId() == thread && context; }

    void deliver(RuneWinTouchpadKind kind, int32_t current = 0, int32_t previous = 0, const float *matrix = nullptr) {
        if (!connected()) return;
        int32_t flags = notify(context, kind, current, previous, matrix);
        if ((flags & RUNE_WIN_DM_RESET) && context && viewport) {
            if (FAILED(viewport->ZoomToRect(0, 0, (float)size.right, (float)size.bottom, FALSE)) &&
                content && context) {
                const float identity[6] = {1, 0, 0, 1, 0, 0};
                content->SyncContentTransform(identity, 6);
            }
        }
        if ((flags & RUNE_WIN_DM_WAKE) && context) rune_request_window_paint(hwnd, FALSE);
    }

    HRESULT STDMETHODCALLTYPE OnViewportStatusChanged(IDirectManipulationViewport *,
            DIRECTMANIPULATION_STATUS current, DIRECTMANIPULATION_STATUS previous) override {
        if (connected()) {
            Call guard(this);
            deliver(RUNE_WIN_DM_STATUS, current, previous);
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE OnViewportUpdated(IDirectManipulationViewport *) override { return S_OK; }

    HRESULT STDMETHODCALLTYPE OnContentUpdated(IDirectManipulationViewport *,
                                              IDirectManipulationContent *updated) override {
        if (updated && connected()) {
            Call guard(this);
            float matrix[6];
            if (SUCCEEDED(updated->GetContentTransform(matrix, 6))) deliver(RUNE_WIN_DM_TRANSFORM, 0, 0, matrix);
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE OnInteraction(IDirectManipulationViewport2 *,
                                           DIRECTMANIPULATION_INTERACTION_TYPE interaction) override {
        if (connected()) {
            Call guard(this);
            deliver(RUNE_WIN_DM_INTERACTION, interaction);
        }
        return S_OK;
    }

    bool resize() {
        RECT rect = {};
        GetClientRect(hwnd, &rect);
        // Zero-sized viewports make Direct Manipulation reject the config.
        if (rect.right <= 0) rect.right = 1000;
        if (rect.bottom <= 0) rect.bottom = 1000;
        if (EqualRect(&rect, &size)) return true;
        if (FAILED(viewport->SetViewportRect(&rect))) return false;
        size = rect;
        return true;
    }

    bool start() {
        if (FAILED(CoCreateInstance(__uuidof(DirectManipulationManager), nullptr,
                                    CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&manager)))) return false;
        if (FAILED(manager->GetUpdateManager(IID_PPV_ARGS(&updates)))) return false;
        if (FAILED(manager->CreateViewport(nullptr, hwnd, IID_PPV_ARGS(&viewport)))) return false;
        const auto config = static_cast<DIRECTMANIPULATION_CONFIGURATION>(
            DIRECTMANIPULATION_CONFIGURATION_INTERACTION |
            DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_X | DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_Y |
            DIRECTMANIPULATION_CONFIGURATION_TRANSLATION_INERTIA |
            DIRECTMANIPULATION_CONFIGURATION_RAILS_X | DIRECTMANIPULATION_CONFIGURATION_RAILS_Y |
            DIRECTMANIPULATION_CONFIGURATION_SCALING);
        if (FAILED(viewport->ActivateConfiguration(config)) ||
            FAILED(viewport->SetViewportOptions(DIRECTMANIPULATION_VIEWPORT_OPTIONS_MANUALUPDATE)) ||
            FAILED(viewport->AddEventHandler(hwnd, this, &cookie))) return false;
        subscribed = true;
        if (!resize()) return false;
        IDirectManipulationPrimaryContent *primary = nullptr;
        if (SUCCEEDED(viewport->GetPrimaryContent(IID_PPV_ARGS(&primary)))) {
            primary->SetZoomBoundaries(0.1f, 10.0f);
            primary->Release();
        }
        viewport->GetPrimaryContent(IID_PPV_ARGS(&content));
        if (FAILED(manager->Activate(hwnd))) return false;
        activated = true;
        if (FAILED(viewport->Enable())) return false;
        enabled = true;
        updates->Update(nullptr);
        return true;
    }

    void shutdown() {
        if (viewport) {
            if (enabled) viewport->Stop();
            if (subscribed) viewport->RemoveEventHandler(cookie);
            if (enabled) viewport->Disable();
            viewport->Abandon();
        }
        if (activated) manager->Deactivate(hwnd);
        if (content) content->Release();
        if (viewport) viewport->Release();
        if (updates) updates->Release();
        if (manager) manager->Release();
        Release();
        CoUninitialize();
    }
};

RuneTouchpad *rune_touchpad_open(HWND hwnd, void *context, RuneWinTouchpadNotify notify) {
    if (!hwnd || !context || !notify || GetWindowThreadProcessId(hwnd, nullptr) != GetCurrentThreadId()) return nullptr;
    // Both S_OK and S_FALSE require a balancing CoUninitialize. On
    // RPC_E_CHANGED_MODE the legacy wheel path remains in control.
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE))) return nullptr;
    auto *pad = new (std::nothrow) RuneTouchpad(hwnd, context, notify);
    if (!pad) {
        CoUninitialize();
        return nullptr;
    }
    if (!pad->start()) {
        rune_touchpad_close(pad);
        return nullptr;
    }
    return pad;
}

void rune_touchpad_close(RuneTouchpad *pad) {
    if (!pad || !pad->connected()) return;
    pad->context = nullptr;
    if (!pad->calls) pad->shutdown();
}

void rune_touchpad_resize(RuneTouchpad *pad) {
    RuneTouchpad::Call guard(pad);
    pad->resize();
}

BOOL rune_touchpad_contact(RuneTouchpad *pad, UINT32 pointer_id) {
    POINTER_INPUT_TYPE type;
    if (!GetPointerType(pointer_id, &type) || type != PT_TOUCHPAD) return FALSE;
    RuneTouchpad::Call guard(pad);
    if (FAILED(pad->viewport->SetContact(pointer_id))) return FALSE;
    pad->deliver(RUNE_WIN_DM_CONTACT);
    return TRUE;
}

void rune_touchpad_poll(RuneTouchpad *pad, BOOL cancel) {
    RuneTouchpad::Call guard(pad);
    if (cancel) pad->viewport->Stop();
    else pad->updates->Update(nullptr);
}
#endif
