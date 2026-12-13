#ifdef _WIN32
#include "WindowAcrylic.hpp"
#include <atomic>
#include <new>
#include <utility>

namespace rune_material {
namespace {
// D2D1Flood, D2D1Blend and D2D1ColorMatrix from d2d1effects.h.
constexpr GUID floodID{0x61c23c20,0xae69,0x4d8e,{0x94,0xcf,0x50,0x07,0x8d,0xf6,0x38,0xf2}};
constexpr GUID blendID{0x81c5b77b,0x13f8,0x4cdd,{0xad,0x20,0xc8,0x90,0x54,0x7a,0xc6,0x5d}};
constexpr GUID matrixID{0x921f03d6,0x641c,0x47df,{0x85,0x2d,0xb4,0xbb,0x61,0x53,0xae,0x11}};
constexpr INT32 direct = 1, matrixAlphaMode = 8, colorToVector4 = 10;
constexpr UINT32 blendColor = 22, blendLuminosity = 23;

using Source = ComPtr<IGraphicsEffectSource>;
struct Property {
    LPCWSTR name = nullptr;
    INT32 mapping = direct;
    ComPtr<IPropertyValue> value;
};

// A small immutable Direct2D effect graph exported through the documented
// IGraphicsEffectD2D1Interop interface. No Win2D runtime is required.
class Effect : public IGraphicsEffect, public IGraphicsEffectSource, public IGraphicsEffectD2D1Interop {
    std::atomic<ULONG> refs{1};
    GUID type;
    HSTRING name = nullptr;
    Property properties[3];
    Source sources[2];
    UINT32 propertyCount = 0, sourceCount = 0;
public:
    explicit Effect(GUID id) : type(id) {}
    ~Effect() { WindowsDeleteString(name); }

    HRESULT setup(PCWSTR label, const Source &a = {}, const Source &b = {}) {
        if (a) sources[sourceCount++] = a;
        if (b) sources[sourceCount++] = b;
        return WindowsCreateString(label, static_cast<UINT32>(wcslen(label)), &name);
    }
    HRESULT add(LPCWSTR label, INT32 mapping, IInspectable *property) {
        if (propertyCount >= 3) return E_INVALIDARG;
        auto &p = properties[propertyCount++];
        p.name = label;
        p.mapping = mapping;
        return as(property, p.value);
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == __uuidof(IUnknown) || iid == __uuidof(IInspectable) || iid == __uuidof(IGraphicsEffect))
            *out = static_cast<IGraphicsEffect *>(this);
        else if (iid == __uuidof(IGraphicsEffectSource)) *out = static_cast<IGraphicsEffectSource *>(this);
        else if (iid == IGraphicsEffectD2D1Interop::interfaceId) *out = static_cast<IGraphicsEffectD2D1Interop *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = --refs;
        if (!n) delete this;
        return n;
    }
    HRESULT STDMETHODCALLTYPE GetIids(ULONG *count, IID **out) override {
        if (!count || !out) return E_POINTER;
        *count = 0;
        *out = static_cast<IID *>(CoTaskMemAlloc(sizeof(IID) * 3));
        if (!*out) return E_OUTOFMEMORY;
        (*out)[0] = __uuidof(IGraphicsEffect);
        (*out)[1] = __uuidof(IGraphicsEffectSource);
        (*out)[2] = IGraphicsEffectD2D1Interop::interfaceId;
        *count = 3;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeClassName(HSTRING *out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetTrustLevel(TrustLevel *out) override {
        if (!out) return E_POINTER;
        *out = BaseTrust;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_Name(HSTRING *out) override { return WindowsDuplicateString(name, out); }
    HRESULT STDMETHODCALLTYPE put_Name(HSTRING input) override {
        HSTRING copy = nullptr;
        HRESULT hr = WindowsDuplicateString(input, &copy);
        if (FAILED(hr)) return hr;
        WindowsDeleteString(name);
        name = copy;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEffectId(GUID *out) override {
        if (!out) return E_POINTER;
        *out = type;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetNamedPropertyMapping(PCWSTR label, UINT32 *index, INT32 *mapping) override {
        if (!label || !index || !mapping) return E_INVALIDARG;
        for (UINT32 i = 0; i < propertyCount; ++i) {
            if (wcscmp(properties[i].name, label) == 0) {
                *index = i;
                *mapping = properties[i].mapping;
                return S_OK;
            }
        }
        return E_INVALIDARG;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyCount(UINT32 *out) override {
        if (!out) return E_POINTER;
        *out = propertyCount;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetProperty(UINT32 i, IInspectable **out) override {
        if (!out || i >= propertyCount) return E_INVALIDARG;
        *out = properties[i].value.Get();
        (*out)->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetSource(UINT32 i, IGraphicsEffectSource **out) override {
        if (!out || i >= sourceCount) return E_INVALIDARG;
        *out = sources[i].Get();
        (*out)->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetSourceCount(UINT32 *out) override {
        if (!out) return E_POINTER;
        *out = sourceCount;
        return S_OK;
    }
};

#define RUNE_TRY(op) do { const HRESULT status = (op); if (FAILED(status)) return status; } while (0)

HRESULT colorStage(IPropertyValueStatics *props, LPCWSTR colorLabel, const float *rgba,
                   LPCWSTR blendLabel, UINT32 mode, Source &background) {
    ComPtr<Effect> color, blend;
    color.Attach(new (std::nothrow) Effect(floodID));
    blend.Attach(new (std::nothrow) Effect(blendID));
    if (!color || !blend) return E_OUTOFMEMORY;
    RUNE_TRY(color->setup(colorLabel));
    ComPtr<IInspectable> value;
    RUNE_TRY(props->CreateSingleArray(4, const_cast<float *>(rgba), &value));
    RUNE_TRY(color->add(L"Color", colorToVector4, value.Get()));
    RUNE_TRY(blend->setup(blendLabel, background, Source(static_cast<IGraphicsEffectSource *>(color.Get()))));
    RUNE_TRY(props->CreateUInt32(mode, &value));
    RUNE_TRY(blend->add(L"Mode", direct, value.Get()));
    background = static_cast<IGraphicsEffectSource *>(blend.Get());
    return S_OK;
}

HRESULT saturate(IPropertyValueStatics *props, const float *matrix, Source &background) {
    ComPtr<Effect> effect;
    effect.Attach(new (std::nothrow) Effect(matrixID));
    if (!effect) return E_OUTOFMEMORY;
    RUNE_TRY(effect->setup(L"Saturation", background));
    ComPtr<IInspectable> value;
    RUNE_TRY(props->CreateSingleArray(20, const_cast<float *>(matrix), &value));
    RUNE_TRY(effect->add(L"ColorMatrix", direct, value.Get()));
    RUNE_TRY(props->CreateUInt32(1, &value)); // D2D1_COLORMATRIX_ALPHA_MODE_PREMULTIPLIED
    RUNE_TRY(effect->add(L"AlphaMode", matrixAlphaMode, value.Get()));
    RUNE_TRY(props->CreateBoolean(true, &value));
    RUNE_TRY(effect->add(L"ClampOutput", direct, value.Get()));
    background = static_cast<IGraphicsEffectSource *>(effect.Get());
    return S_OK;
}
} // namespace

HRESULT createEffect(Cmp::ICompositor *compositor, Cmp::ICompositionBrush *backdrop, const float *saturation20,
                     const float *luminosity4, const float *tint4, ComPtr<Cmp::ICompositionBrush> &result) {
    ComPtr<ICompositionEffectSourceParameterFactory> parameters;
    RUNE_TRY(factory(L"Windows.UI.Composition.CompositionEffectSourceParameter", parameters));
    String name(L"Backdrop");
    ComPtr<IInspectable> parameter;
    RUNE_TRY(parameters->Create(name.get(), &parameter));
    Source background;
    RUNE_TRY(as(parameter.Get(), background));
    ComPtr<IPropertyValueStatics> props;
    RUNE_TRY(factory(L"Windows.Foundation.PropertyValue", props));
    if (saturation20) RUNE_TRY(saturate(props.Get(), saturation20, background));
    // WinUI's perceptual blend ordering intentionally uses the Direct2D
    // Color operator for luminosity and Luminosity for the final tint.
    RUNE_TRY(colorStage(props.Get(), L"LuminosityColor", luminosity4, L"LuminosityBlend", blendColor, background));
    RUNE_TRY(colorStage(props.Get(), L"TintColor", tint4, L"ColorBlend", blendLuminosity, background));
    ComPtr<IGraphicsEffect> root;
    RUNE_TRY(as(background.Get(), root));
    ComPtr<Cmp::ICompositionEffectFactory> effects;
    RUNE_TRY(compositor->CreateEffectFactory(root.Get(), &effects));
    ComPtr<Cmp::ICompositionEffectBrush> brush;
    HRESULT extended = S_OK;
    Cmp::CompositionEffectFactoryLoadStatus status{};
    HRESULT hr = effects->get_ExtendedError(&extended);
    if (SUCCEEDED(hr)) hr = extended;
    if (SUCCEEDED(hr)) hr = effects->get_LoadStatus(&status);
    // CompositionEffectFactoryLoadStatus.Success or Pending.
    if (SUCCEEDED(hr) && static_cast<int>(status) != 0 && static_cast<int>(status) != 2) hr = E_FAIL;
    if (SUCCEEDED(hr)) hr = effects->CreateBrush(&brush);
    close(effects);
    if (FAILED(hr)) return hr;
    hr = brush->SetSourceParameter(name.get(), backdrop);
    if (SUCCEEDED(hr)) hr = as(brush.Get(), result);
    if (FAILED(hr)) close(brush);
    return hr;
}
} // namespace rune_material
#endif
