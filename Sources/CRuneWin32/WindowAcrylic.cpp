#ifdef _WIN32
#include "WindowAcrylic.hpp"
#include "include/CRuneWin32.h"
#include <dwmapi.h>
#include <atomic>
#include <memory>
#include <new>
#include <utility>

using namespace rune_material;

namespace {
#define RUNE_HR(op) do { const HRESULT status = (op); if (FAILED(status)) return status; } while (0)

struct QueueOptions { DWORD size; int type, apartment; };
using CreateQueue = HRESULT(WINAPI *)(QueueOptions, IInspectable **);

struct Apartment {
    HRESULT status = RoInitialize(RO_INIT_SINGLETHREADED);
    ComPtr<IInspectable> dispatcher;
    ~Apartment() {
        dispatcher.Reset();
        if (SUCCEEDED(status)) RoUninitialize();
    }

    HRESULT ensure() {
        if (FAILED(status) && status != RPC_E_CHANGED_MODE) return status;
        if (dispatcher) return S_OK;
        ComPtr<IDispatcherQueueStatics> queues;
        if (SUCCEEDED(factory(L"Windows.System.DispatcherQueue", queues)) &&
            SUCCEEDED(queues->GetForCurrentThread(&dispatcher)) && dispatcher) return S_OK;
        static CreateQueue create = [] {
            const auto dll = LoadLibraryExW(L"CoreMessaging.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
            return dll ? reinterpret_cast<CreateQueue>(GetProcAddress(dll, "CreateDispatcherQueueController"))
                       : nullptr;
        }();
        if (!create) return E_NOINTERFACE;
        // DQTYPE_THREAD_CURRENT, DQTAT_COM_NONE (the UI thread owns COM).
        RUNE_HR(create({sizeof(QueueOptions), 2, 0}, &dispatcher));
        return dispatcher ? S_OK : E_UNEXPECTED;
    }
};
thread_local Apartment apartment;

HRESULT compositor(ComPtr<Cmp::ICompositor> &output) {
    String name(L"Windows.UI.Composition.Compositor");
    ComPtr<IInspectable> value;
    RUNE_HR(RoActivateInstance(name.get(), &value));
    return as(value.Get(), output);
}

HRESULT makeBackdrop(Cmp::ICompositor *owner, ComPtr<Cmp::ICompositionBrush> &output) {
    ComPtr<ICompositor3> host;
    ComPtr<IInspectable> brush;
    RUNE_HR(as(owner, host));
    RUNE_HR(host->CreateHostBackdropBrush(&brush));
    return as(brush.Get(), output);
}

HRESULT children(IInspectable *parent, ComPtr<Cmp::IVisualCollection> &result) {
    ComPtr<Cmp::IContainerVisual> container;
    RUNE_HR(as(parent, container));
    return container->get_Children(&result);
}

struct Sprite {
    ComPtr<Cmp::ISpriteVisual> sprite;
    ComPtr<Cmp::IVisual> visual;

    HRESULT create(Cmp::ICompositor *owner, IInspectable *parent, Cmp::ICompositionBrush *brush) {
        RUNE_HR(owner->CreateSpriteVisual(&sprite));
        RUNE_HR(as(sprite.Get(), visual));
        RUNE_HR(sprite->put_Brush(brush));
        RUNE_HR(visual->put_IsVisible(false));
        ComPtr<Cmp::IVisualCollection> collection;
        RUNE_HR(children(parent, collection));
        return collection->InsertAtTop(visual.Get());
    }

    void remove(IInspectable *parent) {
        if (!sprite) return;
        ComPtr<Cmp::IVisualCollection> collection;
        if (visual && SUCCEEDED(children(parent, collection))) (void)collection->Remove(visual.Get());
        visual.Reset();
        close(sprite);
    }
};

struct Slot {
    int32_t id = 0;
    Slot *next = nullptr;
    Sprite base, tint;
    ComPtr<Cmp::ICompositionColorBrush> color;
    ComPtr<Cmp::ICompositionClip> clip;
    ComPtr<ICompositionGeometry> geometry;
    float width = -1, height = -1, radius = -1;
    bool geometric = false;

    void destroy(IInspectable *parent) {
        tint.remove(base.sprite.Get());
        close(color);
        base.remove(parent);
        close(clip);
        close(geometry);
    }

    HRESULT setClip(Cmp::ICompositor *owner, float w, float h, float r, bool geo) {
        if (width == w && height == h && radius == r && geometric == geo) return S_OK;
        ComPtr<IInspectable> result;
        ComPtr<ICompositionGeometry> nextGeometry;
        if (r > 0) {
            const Vector2 corner{r, r};
            if (geo) {
                ComPtr<ICompositor5> shapes;
                ComPtr<ICompositor6> clips;
                ComPtr<IInspectable> rect;
                ComPtr<ICompositionRoundedRectangleGeometry> rounded;
                RUNE_HR(as(owner, shapes));
                RUNE_HR(as(owner, clips));
                RUNE_HR(shapes->CreateRoundedRectangleGeometry(&rect));
                RUNE_HR(as(rect.Get(), rounded));
                RUNE_HR(rounded->SetSize({w, h}));
                RUNE_HR(rounded->SetCornerRadius(corner));
                RUNE_HR(as(rect.Get(), nextGeometry));
                RUNE_HR(clips->CreateGeometricClipWithGeometry(nextGeometry.Get(), &result));
            } else {
                ComPtr<ICompositor7> clips;
                RUNE_HR(as(owner, clips));
                RUNE_HR(clips->CreateRectangleClipWithSidesAndRadius(0, 0, w, h, corner, corner, corner, corner, &result));
            }
        }
        ComPtr<Cmp::ICompositionClip> nextClip;
        if (result) RUNE_HR(as(result.Get(), nextClip));
        RUNE_HR(base.visual->put_Clip(nextClip.Get()));
        close(clip);
        close(geometry);
        clip = std::move(nextClip);
        geometry = std::move(nextGeometry);
        width = w;
        height = h;
        radius = r;
        geometric = geo;
        return S_OK;
    }

    HRESULT setTint(Cmp::ICompositor *owner, uint32_t argb) {
        if (argb == 0) {
            tint.remove(base.sprite.Get());
            close(color);
            return S_OK;
        }
        UI::Color value{BYTE(argb >> 24), BYTE(argb >> 16), BYTE(argb >> 8), BYTE(argb)};
        if (!color) {
            RUNE_HR(owner->CreateColorBrushWithColor(value, &color));
            ComPtr<Cmp::ICompositionBrush> brush;
            RUNE_HR(as(color.Get(), brush));
            RUNE_HR(tint.create(owner, base.sprite.Get(), brush.Get()));
        } else {
            RUNE_HR(color->put_Color(value));
        }
        RUNE_HR(tint.visual->put_Size({width, height}));
        return tint.visual->put_IsVisible(true);
    }
};

// TypedEventHandler<UISettings, IInspectable> and
// TypedEventHandler<CompositionCapabilities, IInspectable>. Both
// delegate types are agile and have the same Invoke ABI.
struct SettingsEvent : IUnknown {
    static constexpr GUID interfaceId{0x2dbdba9d, 0x20da, 0x519d, {0x90, 0x78, 0x09, 0xf8, 0x35, 0xbc, 0x5b, 0xc7}};
    virtual HRESULT STDMETHODCALLTYPE Invoke(IInspectable *, IInspectable *) = 0;
};
struct CapabilitiesEvent : IUnknown {
    static constexpr GUID interfaceId{0x6e8cc6f4, 0x6cf5, 0x5994, {0x94, 0x47, 0x72, 0x61, 0x71, 0x23, 0x6e, 0xa8}};
    virtual HRESULT STDMETHODCALLTYPE Invoke(IInspectable *, IInspectable *) = 0;
};

template<class Event>
struct Notification : Event {
    std::atomic<ULONG> refs{1};
    SRWLOCK lock = SRWLOCK_INIT;
    HWND window = nullptr;
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (id != __uuidof(IUnknown) && id != Event::interfaceId && id != __uuidof(IAgileObject))
            return E_NOINTERFACE;
        *out = static_cast<Event *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG count = --refs;
        if (!count) delete this;
        return count;
    }
    HRESULT STDMETHODCALLTYPE Invoke(IInspectable *, IInspectable *) override {
        // Windows may call from any apartment. Every query and COM
        // mutation stays on the window thread.
        AcquireSRWLockShared(&lock);
        if (window) PostMessageW(window, WM_SETTINGCHANGE, 0, 0);
        ReleaseSRWLockShared(&lock);
        return S_OK;
    }
    void disconnect() {
        AcquireSRWLockExclusive(&lock);
        window = nullptr;
        ReleaseSRWLockExclusive(&lock);
    }
};
} // namespace

struct RuneWinEffectsWatch {
    ComPtr<IUISettings4> settings;
    ComPtr<ICompositionCapabilities> capabilities;
    ComPtr<Notification<SettingsEvent>> advanced;
    ComPtr<Notification<CapabilitiesEvent>> composition;
    INT64 settingsToken = 0, capabilitiesToken = 0;

    void start(HWND hwnd) {
        if (FAILED(apartment.status) && apartment.status != RPC_E_CHANGED_MODE) return;
        String type(L"Windows.UI.ViewManagement.UISettings");
        ComPtr<IInspectable> instance;
        if (SUCCEEDED(RoActivateInstance(type.get(), &instance)) &&
            SUCCEEDED(as(instance.Get(), settings))) {
            advanced.Attach(new (std::nothrow) Notification<SettingsEvent>);
            if (advanced) {
                advanced->window = hwnd;
                if (FAILED(settings->AdvancedEffectsEnabledChanged(advanced.Get(), &settingsToken)))
                    advanced.Reset();
            }
        }
        // Unpackaged programs may have no current application view.
        // In that case the settings and DWM checks remain authoritative.
        ComPtr<ICompositionCapabilitiesStatics> api;
        ComPtr<IInspectable> view;
        if (SUCCEEDED(factory(L"Windows.UI.Composition.CompositionCapabilities", api)) &&
            SUCCEEDED(api->GetForCurrentView(&view)) && SUCCEEDED(as(view.Get(), capabilities))) {
            composition.Attach(new (std::nothrow) Notification<CapabilitiesEvent>);
            if (composition) {
                composition->window = hwnd;
                if (FAILED(capabilities->Changed(composition.Get(), &capabilitiesToken)))
                    composition.Reset();
            }
        }
    }

    ~RuneWinEffectsWatch() {
        if (advanced) {
            advanced->disconnect();
            settings->RemoveAdvancedEffectsEnabledChanged(settingsToken);
        }
        if (composition) {
            composition->disconnect();
            capabilities->RemoveChanged(capabilitiesToken);
        }
    }
};

RuneWinEffectsWatch *rune_win_material_watch(void *hwnd) {
    if (!hwnd) return nullptr;
    auto *watch = new (std::nothrow) RuneWinEffectsWatch;
    if (watch) watch->start(static_cast<HWND>(hwnd));
    return watch;
}

void rune_win_material_unwatch(RuneWinEffectsWatch *watch) { delete watch; }

struct RuneWinAcrylicBrush {
    ComPtr<Cmp::ICompositionBrush> brush;
    ~RuneWinAcrylicBrush() { close(brush); }
};

struct RuneWinAcrylicTarget {
    ComPtr<Cmp::ICompositor> owner;
    ComPtr<Cmp::ICompositionTarget> target;
    ComPtr<Cmp::IContainerVisual> root;
    ComPtr<Cmp::ICompositionBrush> backdrop;
    Slot *first = nullptr;

    Slot **link(int32_t id) {
        Slot **result = &first;
        while (*result && (*result)->id != id) result = &(*result)->next;
        return result;
    }

    HRESULT create(HWND hwnd) {
        RUNE_HR(apartment.ensure());
        RUNE_HR(compositor(owner));
        ComPtr<ICompositorDesktopInterop> interop;
        RUNE_HR(as(owner.Get(), interop));
        ComPtr<IInspectable> desktop;
        RUNE_HR(interop->CreateDesktopWindowTarget(hwnd, FALSE, &desktop));
        RUNE_HR(as(desktop.Get(), target));
        RUNE_HR(owner->CreateContainerVisual(&root));
        ComPtr<Cmp::IVisual> visual;
        RUNE_HR(as(root.Get(), visual));
        RUNE_HR(target->put_Root(visual.Get()));
        return makeBackdrop(owner.Get(), backdrop);
    }

    ~RuneWinAcrylicTarget() {
        while (first) rune_win_material_remove(this, first->id);
        if (target) (void)target->put_Root(nullptr);
        close(target);
        close(root);
        close(backdrop);
        close(owner);
    }
};

int32_t rune_win_material_composed(int32_t *enabled) {
    if (!enabled) return E_POINTER;
    BOOL dwm = FALSE;
    RUNE_HR(DwmIsCompositionEnabled(&dwm));
    *enabled = dwm != FALSE;
    return S_OK;
}

int32_t rune_win_material_dispatcher(void) { return apartment.ensure(); }

int32_t rune_win_material_compositor(RuneWinAcrylicTarget **target) {
    if (!target) return E_POINTER;
    *target = nullptr;
    std::unique_ptr<RuneWinAcrylicTarget> value(new (std::nothrow) RuneWinAcrylicTarget);
    if (!value) return E_OUTOFMEMORY;
    RUNE_HR(compositor(value->owner));
    *target = value.release();
    return S_OK;
}

int32_t rune_win_material_backdrop(RuneWinAcrylicTarget *target) {
    if (!target || !target->owner || target->backdrop) return E_INVALIDARG;
    return makeBackdrop(target->owner.Get(), target->backdrop);
}

void rune_win_material_release_backdrop(RuneWinAcrylicTarget *target) {
    if (target && !target->root) close(target->backdrop);
}

int32_t rune_win_material_policy(RuneWinEffectsWatch *watch) {
    HIGHCONTRASTW contrast{};
    contrast.cbSize = sizeof(contrast);
    const bool high = SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0)
        && (contrast.dwFlags & HCF_HIGHCONTRASTON);
    SYSTEM_POWER_STATUS power{};
    const bool saver = GetSystemPowerStatus(&power) && power.SystemStatusFlag != 0;
    BOOL dwm = FALSE;
    boolean advanced = true, supported = true;
    if (watch && watch->settings) watch->settings->AdvancedEffectsEnabled(&advanced);
    if (watch && watch->capabilities) watch->capabilities->AreEffectsSupported(&supported);
    const bool composition = SUCCEEDED(DwmIsCompositionEnabled(&dwm)) && dwm && supported;
    return (advanced && !rune_win_reduced_transparency() ? 1 : 0) | (saver ? 2 : 0) | (composition ? 4 : 0)
         | (high ? 8 : 0) | (GetSystemMetrics(SM_REMOTESESSION) ? 16 : 0);
}

int32_t rune_win_material_enable(void *hwnd, int32_t enabled) {
    const BOOL active = enabled ? TRUE : FALSE;
    return DwmSetWindowAttribute(static_cast<HWND>(hwnd), 17 /* DWMWA_USE_HOSTBACKDROPBRUSH */,
                                 &active, sizeof(active));
}

int32_t rune_win_material_create(void *hwnd, RuneWinAcrylicTarget **target) {
    if (!hwnd || !target) return E_INVALIDARG;
    *target = nullptr;
    std::unique_ptr<RuneWinAcrylicTarget> value(new (std::nothrow) RuneWinAcrylicTarget);
    if (!value) return E_OUTOFMEMORY;
    RUNE_HR(value->create(static_cast<HWND>(hwnd)));
    *target = value.release();
    return S_OK;
}

void rune_win_material_destroy(RuneWinAcrylicTarget *target) { delete target; }

int32_t rune_win_material_brush(RuneWinAcrylicTarget *target, const float *saturation20,
                                const float *luminosity4, const float *tint4, RuneWinAcrylicBrush **brush) {
    if (!target || !target->backdrop || !luminosity4 || !tint4 || !brush) return E_INVALIDARG;
    *brush = nullptr;
    std::unique_ptr<RuneWinAcrylicBrush> value(new (std::nothrow) RuneWinAcrylicBrush);
    if (!value) return E_OUTOFMEMORY;
    RUNE_HR(createEffect(target->owner.Get(), target->backdrop.Get(), saturation20, luminosity4, tint4, value->brush));
    *brush = value.release();
    return S_OK;
}

void rune_win_material_release_brush(RuneWinAcrylicBrush *brush) { delete brush; }

void rune_win_material_detach_brushes(RuneWinAcrylicTarget *target) {
    if (!target) return;
    for (auto *slot = target->first; slot; slot = slot->next)
        (void)slot->base.sprite->put_Brush(target->backdrop.Get());
}

int32_t rune_win_material_insert(RuneWinAcrylicTarget *target, int32_t id) {
    if (!target || !target->root || *target->link(id)) return E_INVALIDARG;
    std::unique_ptr<Slot> slot(new (std::nothrow) Slot);
    if (!slot) return E_OUTOFMEMORY;
    slot->id = id;
    RUNE_HR(slot->base.create(target->owner.Get(), target->root.Get(), target->backdrop.Get()));
    slot->next = target->first;
    target->first = slot.release();
    return S_OK;
}

int32_t rune_win_material_update(RuneWinAcrylicTarget *target, int32_t id, float x, float y,
                                 float width, float height, float radius, float opacity,
                                 int32_t geometric, const RuneWinAcrylicBrush *brush, uint32_t flat) {
    if (!target) return E_POINTER;
    auto *slot = *target->link(id);
    if (!slot) return E_INVALIDARG;
    RUNE_HR(slot->base.sprite->put_Brush(brush ? brush->brush.Get() : target->backdrop.Get()));
    auto *visual = slot->base.visual.Get();
    RUNE_HR(visual->put_Offset({x, y, 0}));
    RUNE_HR(visual->put_Size({width, height}));
    RUNE_HR(visual->put_Opacity(opacity));
    RUNE_HR(slot->setClip(target->owner.Get(), width, height, radius, geometric != 0));
    RUNE_HR(slot->setTint(target->owner.Get(), flat));
    return visual->put_IsVisible(true);
}

int32_t rune_win_material_hide(RuneWinAcrylicTarget *target, int32_t id) {
    if (!target) return S_OK;
    auto *slot = *target->link(id);
    if (!slot) return S_OK;
    RUNE_HR(slot->base.visual->put_IsVisible(false));
    return slot->base.visual->put_Opacity(0);
}

void rune_win_material_remove(RuneWinAcrylicTarget *target, int32_t id) {
    if (!target) return;
    auto **link = target->link(id);
    if (!*link) return;
    auto *slot = *link;
    *link = slot->next;
    slot->destroy(target->root.Get());
    delete slot;
}

int32_t rune_win_material_commit(RuneWinAcrylicTarget *target) {
    if (!target) return S_OK;
    ComPtr<ICompositor5> owner;
    ComPtr<IInspectable> commit;
    RUNE_HR(as(target->owner.Get(), owner));
    return owner->RequestCommitAsync(&commit);
}
#endif
