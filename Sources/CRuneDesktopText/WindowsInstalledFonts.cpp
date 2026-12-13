#if defined(_WIN32)
#define NOMINMAX
#include "RuneDesktopText.h"
#include <windows.h>
#include <dwrite_3.h>
#include <wrl/client.h>
#include <new>
#include <cstring>
#include <memory>
#include <string>

using Microsoft::WRL::ComPtr;

namespace {
std::string utf8(const wchar_t *wide, UINT32 length) {
    if (!length || length > 65535) return {};
    const int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, int(length),
                                      nullptr, 0, nullptr, nullptr);
    if (n <= 0) return {};
    std::string result(size_t(n), '\0');
    if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, int(length),
                            &result[0], n, nullptr, nullptr) != n) return {};
    return result;
}

std::string familyName(IDWriteFontFamily *family) {
    ComPtr<IDWriteLocalizedStrings> names;
    if (FAILED(family->GetFamilyNames(&names)) || !names->GetCount()) return {};
    UINT32 index = 0, length = 0;
    BOOL matched = FALSE;
    if (FAILED(names->FindLocaleName(L"en-us", &index, &matched)) || !matched) index = 0;
    if (FAILED(names->GetStringLength(index, &length)) || length > 65535) return {};
    std::unique_ptr<wchar_t[]> wide(new (std::nothrow) wchar_t[length + 1]);
    if (!wide || FAILED(names->GetString(index, wide.get(), length + 1))) return {};
    return utf8(wide.get(), length);
}

std::string localPath(IDWriteFontFace *face) {
    UINT32 count = 0;
    if (FAILED(face->GetFiles(&count, nullptr)) || count != 1) return {};
    ComPtr<IDWriteFontFile> file;
    if (FAILED(face->GetFiles(&count, &file))) return {};
    ComPtr<IDWriteFontFileLoader> loader;
    ComPtr<IDWriteLocalFontFileLoader> local;
    if (FAILED(file->GetLoader(&loader)) || FAILED(loader.As(&local))) return {};
    const void *key = nullptr;
    UINT32 size = 0, length = 0;
    if (FAILED(file->GetReferenceKey(&key, &size)) ||
        FAILED(local->GetFilePathLengthFromKey(key, size, &length)) || length > 65535) return {};
    std::unique_ptr<wchar_t[]> wide(new (std::nothrow) wchar_t[length + 1]);
    if (!wide || FAILED(local->GetFilePathFromKey(key, size, wide.get(), length + 1))) return {};
    return utf8(wide.get(), length);
}

void weightAxis(IDWriteFontFace *face, float &minimum, float &maximum) {
    ComPtr<IDWriteFontFace5> variable;
    if (FAILED(face->QueryInterface(IID_PPV_ARGS(&variable))) || !variable->HasVariations()) return;
    ComPtr<IDWriteFontResource> source;
    if (FAILED(variable->GetFontResource(&source))) return;
    const UINT32 count = source->GetFontAxisCount();
    if (!count || count > 256) return;
    std::unique_ptr<DWRITE_FONT_AXIS_RANGE[]> ranges(new (std::nothrow) DWRITE_FONT_AXIS_RANGE[count]);
    if (!ranges || FAILED(source->GetFontAxisRanges(ranges.get(), count))) return;
    for (UINT32 i = 0; i < count; ++i) {
        if (ranges[i].axisTag == DWRITE_FONT_AXIS_TAG_WEIGHT) {
            minimum = ranges[i].minValue;
            maximum = ranges[i].maxValue;
            return;
        }
    }
}
}

extern "C" void rune_desktop_visit_installed_fonts(void *context, RuneDesktopFontVisitor visit) {
    if (!visit) return;
    ComPtr<IDWriteFactory> factory;
    ComPtr<IDWriteFontCollection> installed;
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                    reinterpret_cast<IUnknown **>(factory.GetAddressOf()))) ||
        FAILED(factory->GetSystemFontCollection(&installed))) return;
    const UINT32 count = installed->GetFontFamilyCount();
    for (UINT32 i = 0; i < count; ++i) {
        ComPtr<IDWriteFontFamily> family;
        if (FAILED(installed->GetFontFamily(i, &family))) continue;
        const std::string name = familyName(family.Get());
        if (name.empty()) continue;
        const UINT32 faces = family->GetFontCount();
        for (UINT32 j = 0; j < faces; ++j) {
            ComPtr<IDWriteFont> font;
            if (FAILED(family->GetFont(j, &font)) || font->GetSimulations() != DWRITE_FONT_SIMULATIONS_NONE) continue;
            ComPtr<IDWriteFont1> modern;
            const bool mono = SUCCEEDED(font.As(&modern)) && modern->IsMonospacedFont();
            ComPtr<IDWriteFontFace> face;
            if (FAILED(font->CreateFontFace(&face))) continue;
            const std::string path = localPath(face.Get());
            float minimum = 0, maximum = 0;
            weightAxis(face.Get(), minimum, maximum);
            visit(context, name.c_str(), path.empty() ? nullptr : path.c_str(), face->GetIndex(),
                  float(font->GetWeight()), minimum, maximum,
                  font->GetStyle() != DWRITE_FONT_STYLE_NORMAL, mono);
        }
    }
}

namespace {
class ScalarSource final : public IDWriteTextAnalysisSource {
    wchar_t text[2] = {};
    wchar_t locale[LOCALE_NAME_MAX_LENGTH] = {};
    UINT32 length = 0;
public:
    ScalarSource(uint32_t scalar, const char *language) {
        if (scalar <= 0xffff) {
            text[0] = wchar_t(scalar);
            length = 1;
        } else {
            scalar -= 0x10000;
            text[0] = wchar_t(0xd800 + (scalar >> 10));
            text[1] = wchar_t(0xdc00 + (scalar & 0x3ff));
            length = 2;
        }
        // Empty explicitly requests DirectWrite's invariant locale. Only
        // an absent language requests the user's default locale.
        if (!language || !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, language,
                -1, locale, LOCALE_NAME_MAX_LENGTH)) GetUserDefaultLocaleName(locale, LOCALE_NAME_MAX_LENGTH);
    }
    UINT32 size() const { return length; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != __uuidof(IUnknown) && iid != __uuidof(IDWriteTextAnalysisSource)) return E_NOINTERFACE;
        *out = static_cast<IDWriteTextAnalysisSource *>(this);
        return S_OK;
    }
    // Borrowed only for the synchronous MapCharacters call.
    ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE GetTextAtPosition(UINT32 pos, const WCHAR **out, UINT32 *count) override {
        *out = pos < length ? text + pos : nullptr;
        *count = pos < length ? length - pos : 0;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetTextBeforePosition(UINT32 pos, const WCHAR **out, UINT32 *count) override {
        *out = pos && pos <= length ? text : nullptr;
        *count = pos <= length ? pos : 0;
        return S_OK;
    }
    DWRITE_READING_DIRECTION STDMETHODCALLTYPE GetParagraphReadingDirection() override {
        return DWRITE_READING_DIRECTION_LEFT_TO_RIGHT;
    }
    HRESULT STDMETHODCALLTYPE GetLocaleName(UINT32 pos, UINT32 *count, const WCHAR **out) override {
        *count = pos < length ? length - pos : 0;
        *out = locale;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetNumberSubstitution(UINT32 pos, UINT32 *count, IDWriteNumberSubstitution **out) override {
        *count = pos < length ? length - pos : 0;
        *out = nullptr;
        return S_OK;
    }
};
}

extern "C" int32_t rune_desktop_fallback_family(uint32_t scalar, const char *locale, int32_t mono,
    char *family, int32_t capacity) {
    return rune_windows_fallback_family_with_scale(scalar, locale, mono, family, capacity, nullptr);
}

extern "C" int32_t rune_windows_fallback_family_with_scale(uint32_t scalar, const char *locale, int32_t mono,
    char *family, int32_t capacity, float *opticalScale) {
    if (opticalScale) *opticalScale = 1;
    if (!family || capacity < 2 || scalar > 0x10ffff || (scalar >= 0xd800 && scalar <= 0xdfff)) return 0;
    ComPtr<IDWriteFactory2> factory;
    ComPtr<IDWriteFontFallback> fallback;
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory2),
            reinterpret_cast<IUnknown **>(factory.GetAddressOf()))) ||
        FAILED(factory->GetSystemFontFallback(&fallback))) return 0;
    ScalarSource source(scalar, locale);
    ComPtr<IDWriteFont> font;
    UINT32 mapped = 0;
    FLOAT scale = 1;
    if (FAILED(fallback->MapCharacters(&source, 0, source.size(), nullptr, mono ? L"Consolas" : L"Segoe UI",
            DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
            &mapped, &font, &scale)) || !font || mapped != source.size()) return 0;
    BOOL has = FALSE;
    ComPtr<IDWriteFontFamily> selected;
    if (FAILED(font->HasCharacter(scalar, &has)) || !has || FAILED(font->GetFontFamily(&selected))) return 0;
    const std::string name = familyName(selected.Get());
    if (name.empty() || name.size() >= size_t(capacity)) return 0;
    if (opticalScale) *opticalScale = scale;
    std::memcpy(family, name.c_str(), name.size() + 1);
    return int32_t(name.size());
}
#endif
