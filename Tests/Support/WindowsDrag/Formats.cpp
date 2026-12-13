// cl /EHsc /std:c++17 /I Sources\CRuneWin32\include Tests\Support\WindowsDrag\Formats.cpp Sources\CRuneWin32\OutboundDrag.cpp Sources\CRuneWin32\PromisedDataObject.cpp ole32.lib shell32.lib shlwapi.lib user32.lib gdi32.lib comctl32.lib uuid.lib
// In-process delayed data transfer. No clipboard or interactive drag is used.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include "RuneDragSource.h"
#include "../../../Sources/CRuneWin32/DragDataObject.hpp"

namespace {
bool offer(IDataObject *object, const wchar_t *name, const void *bytes, size_t count) {
    return rune_win_drag_offer_custom(object, reinterpret_cast<const uint16_t *>(name),
                                      static_cast<const uint8_t *>(bytes), count) != 0;
}
void verify(IDataObject *object, const wchar_t *name, const void *bytes, size_t count) {
    assert(offer(object, name, bytes, count));
    auto format = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(name));
    FORMATETC request{format, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM storage{};
    assert(object->QueryGetData(&request) == S_OK);
    assert(object->GetData(&request, &storage) == S_OK && storage.tymed == TYMED_HGLOBAL);
    assert(GlobalSize(storage.hGlobal) >= count);
    auto value = GlobalLock(storage.hGlobal);
    assert(value && !std::memcmp(value, bytes, count));
    GlobalUnlock(storage.hGlobal);
    ReleaseStgMedium(&storage);
}
}

int main() {
    assert(SUCCEEDED(OleInitialize(nullptr)));
    IDataObject *object = rune_drag::emptySource();
    assert(object);
    const char data[] = "test";
    verify(object, L"application/x-rune-test-0", data, sizeof(data));
    verify(object, L"APPLICATION/X-RUNE-TEST-0", data, sizeof(data));
    wchar_t type[64] = {};
    for (int i = 1; i < 256; ++i) {
        std::swprintf(type, 64, L"application/x-rune-test-%d", i);
        assert(offer(object, type, data, sizeof(data)));
    }
    assert(!offer(object, L"application/x-rune-overflow", data, sizeof(data)));
    verify(object, L"application/x-rune-test-0", data, sizeof(data));
    // Fixed native formats are independent of the dynamic-name budget.
    const wchar_t link[] = L"https://example.org/docs";
    const char ascii[] = "https://example.org/docs";
    const char html[] = "Version:1.0\r\nStartHTML:0000000100";
    const char rtf[] = "{\\rtf1}";
    const unsigned char png[] = {137,80,78,71};
    verify(object, L"UniformResourceLocatorW", link, sizeof(link));
    verify(object, L"UniformResourceLocator", ascii, sizeof(ascii));
    verify(object, L"HTML Format", html, sizeof(html));
    verify(object, L"Rich Text Format", rtf, sizeof(rtf));
    verify(object, L"PNG", png, sizeof(png));
    object->Release();
    OleUninitialize();
    std::puts("OLE registered MIME cache and native formats passed");
    return 0;
}
