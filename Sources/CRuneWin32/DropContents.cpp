#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <memory>
#include "RuneDropOffer.h"

namespace {

// The Shell accepts lindex == -1 for a single descriptor. Multi-item
// transfers must address the original index, even if a folder was skipped.
FORMATETC contentsFormat(int32_t index) {
    static const auto format = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"FileContents"));
    return { format, nullptr, DVASPECT_CONTENT, index, TYMED_ISTREAM | TYMED_HGLOBAL };
}

bool writeBytes(HANDLE file, const uint8_t *bytes, SIZE_T length) {
    while (length) {
        DWORD count = static_cast<DWORD>(length > 65536 ? 65536 : length);
        DWORD written = 0;
        if (!WriteFile(file, bytes, count, &written, nullptr) || !written || written > count) return false;
        length -= written;
        bytes += written;
    }
    return true;
}

bool copyStream(HANDLE file, IStream *stream, const RuneWinDropOffer *offer) {
    if (!stream) return false;
    std::unique_ptr<uint8_t[]> buffer(new (std::nothrow) uint8_t[65536]);
    if (!buffer) return false;
    for (;;) {
        ULONG count = 0;
        HRESULT hr = stream->Read(buffer.get(), 65536, &count);
        if (!rune_win_drop_is_current(offer) || FAILED(hr) || count > 65536 ||
            !writeBytes(file, buffer.get(), count)) return false;
        if (hr == S_FALSE || !count) return true;
    }
}

bool copyGlobal(HANDLE file, HGLOBAL global, bool hasSize, uint64_t size) {
    if (!global) return false;
    SIZE_T count = GlobalSize(global);
    if (hasSize && size <= count) count = static_cast<SIZE_T>(size);
    if (!count) return true;
    auto bytes = static_cast<const uint8_t *>(GlobalLock(global));
    if (!bytes) return false;
    bool ok = writeBytes(file, bytes, count);
    GlobalUnlock(global);
    return ok;
}

} // namespace

extern "C" int32_t rune_win_drop_has_contents(const RuneWinDropOffer *offer, int32_t index, int32_t single) {
    if (!rune_win_drop_is_current(offer) || !offer->object) return 0;
    auto object = static_cast<IDataObject *>(offer->object);
    auto query = contentsFormat(index);
    if (!query.cfFormat) return 0;
    try {
        if (object->QueryGetData(&query) == S_OK) return rune_win_drop_is_current(offer);
        // Some sources advertise only a generic FileContents descriptor. This
        // fallback probes availability. Reads still use each original index.
        if (!rune_win_drop_is_current(offer)) return 0;
        (void)single;
        query.lindex = -1;
        return object->QueryGetData(&query) == S_OK && rune_win_drop_is_current(offer);
    } catch (...) { return 0; }
}

extern "C" int32_t rune_win_drop_write_contents(const RuneWinDropOffer *offer, int32_t index, int32_t single,
                                                int32_t hasSize, uint64_t size, const uint16_t *destination) {
    if (!rune_win_drop_is_current(offer) || !offer->object || !offer->selected || !destination || !*destination)
        return 0;
    auto object = static_cast<IDataObject *>(offer->object);
    auto query = contentsFormat(index);
    if (!query.cfFormat) return 0;
    STGMEDIUM medium{};
    HRESULT hr;
    try {
        hr = object->GetData(&query, &medium);
        if (single && index == 0 && (hr == DV_E_LINDEX || hr == DV_E_FORMATETC)
            && rune_win_drop_is_current(offer)) {
            query.lindex = -1;
            hr = object->GetData(&query, &medium);
        }
    } catch (...) { return 0; }
    if (FAILED(hr)) return 0;
    auto path = reinterpret_cast<const wchar_t *>(destination);
    HANDLE file = rune_win_drop_is_current(offer)
        ? CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr)
        : INVALID_HANDLE_VALUE;
    bool ok = false;
    if (file != INVALID_HANDLE_VALUE) {
        try {
            if (medium.tymed == TYMED_ISTREAM) ok = copyStream(file, medium.pstm, offer);
            else if (medium.tymed == TYMED_HGLOBAL) ok = copyGlobal(file, medium.hGlobal, hasSize != 0, size);
        } catch (...) { ok = false; }
        ok = CloseHandle(file) && ok;
    }
    try { ReleaseStgMedium(&medium); } catch (...) { ok = false; }
    ok = ok && rune_win_drop_is_current(offer);
    if (file != INVALID_HANDLE_VALUE && !ok) DeleteFileW(path);
    return ok;
}

extern "C" void rune_win_drop_description(const RuneWinDropOffer *offer, int32_t kind,
                                           const uint16_t *message, const uint16_t *insert) {
    if (!offer || !offer->description) return;
    auto desc = static_cast<DROPDESCRIPTION *>(offer->description);
    desc->type = static_cast<DROPIMAGETYPE>(kind);
    lstrcpynW(desc->szMessage, message ? reinterpret_cast<const wchar_t *>(message) : L"", MAX_PATH);
    lstrcpynW(desc->szInsert, insert ? reinterpret_cast<const wchar_t *>(insert) : L"", MAX_PATH);
}
#endif
