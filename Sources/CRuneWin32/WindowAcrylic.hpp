#pragma once
#ifdef _WIN32
// Small WinRT projections for SDK interfaces missing from the Swift
// toolchain's MinGW headers. Only the slots through the last method used
// are needed. GUIDs and vtable positions follow the Windows metadata.
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.foundation.h>
#include <windows.foundation.numerics.h>
#if defined(__MINGW32__)
#include <windows.graphics.directx.h>
namespace ABI::Windows::UI::Composition {
using ABI::Windows::Graphics::DirectX::DirectXAlphaMode;
using ABI::Windows::Graphics::DirectX::DirectXPixelFormat;
using ABI::Windows::Foundation::Numerics::Vector2;
using ABI::Windows::Foundation::Numerics::Vector3;
}
#endif
#include <windows.graphics.effects.h>
#include <windows.ui.composition.h>
#include <wrl/client.h>
#include <type_traits>

namespace rune_material {
using Microsoft::WRL::ComPtr;
namespace UI = ABI::Windows::UI;
namespace Cmp = UI::Composition;
using ABI::Windows::Foundation::Numerics::Vector2;
using ABI::Windows::Graphics::Effects::IGraphicsEffect;
using ABI::Windows::Graphics::Effects::IGraphicsEffectSource;

struct IDispatcherQueueStatics : IInspectable {
    static constexpr GUID interfaceId{0xa96d83d7, 0x9371, 0x4517, {0x92, 0x45, 0xd0, 0x82, 0x4a, 0xc1, 0x2c, 0x74}};
    virtual HRESULT STDMETHODCALLTYPE GetForCurrentThread(IInspectable **) = 0;
};

struct ICompositorDesktopInterop : IUnknown {
    static constexpr GUID interfaceId{0x29e691fa, 0x4567, 0x4dca, {0xb3, 0x19, 0xd0, 0xf2, 0x07, 0xeb, 0x68, 0x07}};
    virtual HRESULT STDMETHODCALLTYPE CreateDesktopWindowTarget(HWND, BOOL, IInspectable **) = 0;
};

struct ICompositor3 : IInspectable {
    static constexpr GUID interfaceId{0xc9dd8ef0, 0x6eb1, 0x4e3c, {0xa6, 0x58, 0x67, 0x5d, 0x9c, 0x64, 0xd4, 0xab}};
    virtual HRESULT STDMETHODCALLTYPE CreateHostBackdropBrush(IInspectable **) = 0;
};

struct ICompositor5 : IInspectable {
    static constexpr GUID interfaceId{0x48ea31ad, 0x7fcd, 0x4076, {0xa7, 0x9c, 0x90, 0xcc, 0x4b, 0x85, 0x2c, 0x9b}};
    virtual void STDMETHODCALLTYPE Reserved0() = 0;
    virtual void STDMETHODCALLTYPE Reserved1() = 0;
    virtual void STDMETHODCALLTYPE Reserved2() = 0;
    virtual void STDMETHODCALLTYPE Reserved3() = 0;
    virtual void STDMETHODCALLTYPE Reserved4() = 0;
    virtual void STDMETHODCALLTYPE Reserved5() = 0;
    virtual void STDMETHODCALLTYPE Reserved6() = 0;
    virtual void STDMETHODCALLTYPE Reserved7() = 0;
    virtual void STDMETHODCALLTYPE Reserved8() = 0;
    virtual void STDMETHODCALLTYPE Reserved9() = 0;
    virtual void STDMETHODCALLTYPE Reserved10() = 0;
    virtual void STDMETHODCALLTYPE Reserved11() = 0;
    virtual void STDMETHODCALLTYPE Reserved12() = 0;
    virtual void STDMETHODCALLTYPE Reserved13() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateRoundedRectangleGeometry(IInspectable **) = 0;
    virtual void STDMETHODCALLTYPE Reserved15() = 0;
    virtual void STDMETHODCALLTYPE Reserved16() = 0;
    virtual void STDMETHODCALLTYPE Reserved17() = 0;
    virtual void STDMETHODCALLTYPE Reserved18() = 0;
    virtual HRESULT STDMETHODCALLTYPE RequestCommitAsync(IInspectable **) = 0;
};

struct ICompositor6 : IInspectable {
    static constexpr GUID interfaceId{0x7a38b2bd, 0xcec8, 0x4eeb, {0x83, 0x0f, 0xd8, 0xd0, 0x7a, 0xed, 0xeb, 0xc3}};
    virtual void STDMETHODCALLTYPE Reserved0() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateGeometricClipWithGeometry(IInspectable *, IInspectable **) = 0;
};

struct ICompositor7 : IInspectable {
    static constexpr GUID interfaceId{0xd3483fad, 0x9a12, 0x53ba, {0xbf, 0xc8, 0x88, 0xb7, 0xff, 0x79, 0x77, 0xc6}};
    virtual void STDMETHODCALLTYPE Reserved0() = 0;
    virtual void STDMETHODCALLTYPE Reserved1() = 0;
    virtual void STDMETHODCALLTYPE Reserved2() = 0;
    virtual void STDMETHODCALLTYPE Reserved3() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateRectangleClipWithSidesAndRadius(float, float, float, float, Vector2, Vector2, Vector2, Vector2, IInspectable **) = 0;
};

struct ICompositionRoundedRectangleGeometry : IInspectable {
    static constexpr GUID interfaceId{0x8770c822, 0x1d50, 0x4b8b, {0xb0, 0x13, 0x7c, 0x9a, 0x0e, 0x46, 0x93, 0x5f}};
    virtual void STDMETHODCALLTYPE Reserved0() = 0;
    virtual HRESULT STDMETHODCALLTYPE SetCornerRadius(Vector2) = 0;
    virtual void STDMETHODCALLTYPE Reserved2() = 0;
    virtual void STDMETHODCALLTYPE Reserved3() = 0;
    virtual void STDMETHODCALLTYPE Reserved4() = 0;
    virtual HRESULT STDMETHODCALLTYPE SetSize(Vector2) = 0;
};

struct ICompositionGeometry : IInspectable {
    static constexpr GUID interfaceId{0xe985217c, 0x6a17, 0x4207, {0xab, 0xd8, 0x5f, 0xd3, 0xdd, 0x61, 0x2a, 0x9d}};
};

struct ICompositionCapabilitiesStatics : IInspectable {
    static constexpr GUID interfaceId{0xf7b7a86e, 0x6416, 0x49e5, {0x8d, 0xdf, 0xaf, 0xe9, 0x49, 0xe2, 0x05, 0x62}};
    virtual HRESULT STDMETHODCALLTYPE GetForCurrentView(IInspectable **) = 0;
};

struct ICompositionCapabilities : IInspectable {
    static constexpr GUID interfaceId{0x8253353e, 0xb517, 0x48bc, {0xb1, 0xe8, 0x4b, 0x35, 0x61, 0xa2, 0xe1, 0x81}};
    virtual HRESULT STDMETHODCALLTYPE AreEffectsSupported(boolean *) = 0;
    virtual HRESULT STDMETHODCALLTYPE AreEffectsFast(boolean *) = 0;
    virtual HRESULT STDMETHODCALLTYPE Changed(IUnknown *, INT64 *) = 0;
    virtual HRESULT STDMETHODCALLTYPE RemoveChanged(INT64) = 0;
};

struct IUISettings4 : IInspectable {
    static constexpr GUID interfaceId{0x52bb3002, 0x919b, 0x4d6b, {0x9b, 0x78, 0x8d, 0xd6, 0x6f, 0xf4, 0xb9, 0x3b}};
    virtual HRESULT STDMETHODCALLTYPE AdvancedEffectsEnabled(boolean *) = 0;
    virtual HRESULT STDMETHODCALLTYPE AdvancedEffectsEnabledChanged(IUnknown *, INT64 *) = 0;
    virtual HRESULT STDMETHODCALLTYPE RemoveAdvancedEffectsEnabledChanged(INT64) = 0;
};

struct ICompositionEffectSourceParameterFactory : IInspectable {
    static constexpr GUID interfaceId{0xb3d9f276, 0xaba3, 0x4724, {0xac, 0xf3, 0xd0, 0x39, 0x74, 0x64, 0xdb, 0x1c}};
    virtual HRESULT STDMETHODCALLTYPE Create(HSTRING, IInspectable **) = 0;
};

struct IPropertyValueStatics : IInspectable {
    static constexpr GUID interfaceId{0x629bdbc8, 0xd932, 0x4ff4, {0x96, 0xb9, 0x8d, 0x96, 0xc5, 0xc1, 0xe8, 0x58}};
    virtual void STDMETHODCALLTYPE Reserved0() = 0;
    virtual void STDMETHODCALLTYPE Reserved1() = 0;
    virtual void STDMETHODCALLTYPE Reserved2() = 0;
    virtual void STDMETHODCALLTYPE Reserved3() = 0;
    virtual void STDMETHODCALLTYPE Reserved4() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateUInt32(UINT32, IInspectable **) = 0;
    virtual void STDMETHODCALLTYPE Reserved6() = 0;
    virtual void STDMETHODCALLTYPE Reserved7() = 0;
    virtual void STDMETHODCALLTYPE Reserved8() = 0;
    virtual void STDMETHODCALLTYPE Reserved9() = 0;
    virtual void STDMETHODCALLTYPE Reserved10() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateBoolean(boolean, IInspectable **) = 0;
    virtual void STDMETHODCALLTYPE Reserved12() = 0;
    virtual void STDMETHODCALLTYPE Reserved13() = 0;
    virtual void STDMETHODCALLTYPE Reserved14() = 0;
    virtual void STDMETHODCALLTYPE Reserved15() = 0;
    virtual void STDMETHODCALLTYPE Reserved16() = 0;
    virtual void STDMETHODCALLTYPE Reserved17() = 0;
    virtual void STDMETHODCALLTYPE Reserved18() = 0;
    virtual void STDMETHODCALLTYPE Reserved19() = 0;
    virtual void STDMETHODCALLTYPE Reserved20() = 0;
    virtual void STDMETHODCALLTYPE Reserved21() = 0;
    virtual void STDMETHODCALLTYPE Reserved22() = 0;
    virtual void STDMETHODCALLTYPE Reserved23() = 0;
    virtual void STDMETHODCALLTYPE Reserved24() = 0;
    virtual void STDMETHODCALLTYPE Reserved25() = 0;
    virtual void STDMETHODCALLTYPE Reserved26() = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateSingleArray(UINT32, float *, IInspectable **) = 0;
};

struct IPropertyValue : IInspectable {
    static constexpr GUID interfaceId{0x4bd682dd, 0x7554, 0x40e9, {0x9a, 0x9b, 0x82, 0x65, 0x4e, 0xde, 0x7e, 0x62}};
};

struct IGraphicsEffectD2D1Interop : IUnknown {
    static constexpr GUID interfaceId{0x2fc57384, 0xa068, 0x44d7, {0xa3, 0x31, 0x30, 0x98, 0x2f, 0xcf, 0x71, 0x77}};
    virtual HRESULT STDMETHODCALLTYPE GetEffectId(GUID *) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetNamedPropertyMapping(PCWSTR, UINT32 *, INT32 *) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetPropertyCount(UINT32 *) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetProperty(UINT32, IInspectable **) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetSource(UINT32, IGraphicsEffectSource **) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetSourceCount(UINT32 *) = 0;
};

// MinGW emulates __uuidof only for its own SDK projections.
template<class T, class = void> struct InterfaceId {
    static REFIID get() { return __uuidof(T); }
};
template<class T> struct InterfaceId<T, std::void_t<decltype(T::interfaceId)>> {
    static REFIID get() { return T::interfaceId; }
};

template<class T, class U>
HRESULT as(U *source, ComPtr<T> &result) {
    return source ? source->QueryInterface(InterfaceId<T>::get(), reinterpret_cast<void **>(result.ReleaseAndGetAddressOf())) : E_POINTER;
}

class String {
    HSTRING value = nullptr;
public:
    explicit String(LPCWSTR text) {
        WindowsCreateString(text, static_cast<UINT32>(wcslen(text)), &value);
    }
    ~String() { WindowsDeleteString(value); }
    String(const String &) = delete;
    String &operator=(const String &) = delete;
    HSTRING get() const { return value; }
};

template<class T>
HRESULT factory(LPCWSTR name, ComPtr<T> &result) {
    String text(name);
    return text.get() ? RoGetActivationFactory(text.get(), T::interfaceId,
        reinterpret_cast<void **>(result.ReleaseAndGetAddressOf())) : E_OUTOFMEMORY;
}

template<class T>
void close(ComPtr<T> &object) {
    if (!object) return;
    ComPtr<ABI::Windows::Foundation::IClosable> closable;
    if (SUCCEEDED(as(object.Get(), closable))) closable->Close();
    object.Reset();
}

HRESULT createEffect(Cmp::ICompositor *compositor, Cmp::ICompositionBrush *backdrop,
                     const float *saturation20, const float *luminosity4, const float *tint4,
                     ComPtr<Cmp::ICompositionBrush> &result);

} // namespace rune_material
#endif
