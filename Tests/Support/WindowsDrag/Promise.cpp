// In-process OLE probe for the production delayed FileContents data object.
// cl /EHsc /std:c++17 /I Sources\CRuneWin32\include Tests\Support\WindowsDrag\Promise.cpp Sources\CRuneWin32\PromisedDataObject.cpp ole32.lib shell32.lib shlwapi.lib user32.lib uuid.lib
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <shldisp.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include "RuneDragSource.h"
#include "../../../Sources/CRuneWin32/DragDataObject.hpp"

IDataObject *rune_win_promised_files(IDataObject *, const RuneWinDragProvider &);

namespace {
struct Provider {
    wchar_t temp[MAX_PATH] = {};
    int retained = 0;
    int requests = 0;
    int writes = 0;
    int cleaned = 0;
    RuneWinDragProvider hooks() {
        RuneWinDragProvider result = {};
        result.context = this;
        result.count = 2;
        result.retain = [](void *ctx) { ++static_cast<Provider *>(ctx)->retained; };
        result.release = [](void *ctx) { --static_cast<Provider *>(ctx)->retained; };
        result.descriptor = [](void *, uint32_t index, uint16_t *name, uint32_t capacity, uint64_t *size) -> int32_t {
            assert(index < 2 && capacity >= 16);
            std::wcscpy(reinterpret_cast<wchar_t *>(name), index == 0 ? L"report.pdf" : L"report (2).pdf");
            *size = 9;
            return index == 0 ? 1 : 0;
        };
        result.materialize = [](void *ctx, uint32_t index, uint16_t *path, uint32_t capacity) -> int32_t {
            auto &source = *static_cast<Provider *>(ctx);
            ++source.requests;
            if (index == 1) return 0;
            assert(index == 0);
            // Win32PromisedFiles keeps the first result for all subsequent streams.
            if (!source.temp[0]) {
                wchar_t folder[MAX_PATH] = {};
                auto n = GetTempPathW(MAX_PATH, folder);
                assert(n > 0 && n < MAX_PATH);
                assert(GetTempFileNameW(folder, L"rne", 0, source.temp));
                HANDLE file = CreateFileW(source.temp, GENERIC_WRITE, 0, nullptr, TRUNCATE_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
                assert(file != INVALID_HANDLE_VALUE);
                DWORD wrote = 0;
                assert(WriteFile(file, "hello PDF", 9, &wrote, nullptr) && wrote == 9);
                CloseHandle(file);
                ++source.writes;
            }
            assert(std::wcslen(source.temp) < capacity);
            std::wcscpy(reinterpret_cast<wchar_t *>(path), source.temp);
            return 1;
        };
        result.cleanup = [](void *ctx) {
            auto &source = *static_cast<Provider *>(ctx);
            ++source.cleaned;
            if (source.temp[0] && DeleteFileW(source.temp)) source.temp[0] = 0;
        };
        return result;
    }
};

CLIPFORMAT named(const wchar_t *name) {
    auto value = RegisterClipboardFormatW(name);
    assert(value != 0);
    return static_cast<CLIPFORMAT>(value);
}

void check(IDataObject *base, bool accept) {
    Provider state;
    auto object = rune_win_promised_files(base, state.hooks());
    assert(object && state.retained == 1);
    FORMATETC descriptor = {named(L"FileGroupDescriptorW"), nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    FORMATETC contents = {named(L"FileContents"), nullptr, DVASPECT_CONTENT, 0, TYMED_ISTREAM};
    FORMATETC marker = {named(L"Rune.PromisedFiles"), nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    IEnumFORMATETC *entries = nullptr;
    assert(object->EnumFormatEtc(DATADIR_GET, &entries) == S_OK);
    bool sawDescriptor = false, sawContents = false;
    FORMATETC item{};
    while (entries->Next(1, &item, nullptr) == S_OK) {
        if (item.cfFormat == descriptor.cfFormat) sawDescriptor = true;
        if (item.cfFormat == contents.cfFormat) sawContents = true;
        assert(item.cfFormat != marker.cfFormat);
        CoTaskMemFree(item.ptd);
    }
    entries->Release();
    assert(sawDescriptor && sawContents);
    assert(base->QueryGetData(&marker) != S_OK && object->QueryGetData(&marker) == S_OK);
    STGMEDIUM medium{};
    assert(object->GetData(&marker, &medium) == S_OK && medium.tymed == TYMED_HGLOBAL);
    ReleaseStgMedium(&medium);
    marker.lindex = 0;
    assert(object->QueryGetData(&marker) == DV_E_LINDEX);
    marker.lindex = -1;
    marker.tymed = TYMED_ISTREAM;
    assert(object->QueryGetData(&marker) == DV_E_TYMED);
    assert(object->GetData(&descriptor, &medium) == S_OK && medium.tymed == TYMED_HGLOBAL);
    auto files = static_cast<FILEGROUPDESCRIPTORW *>(GlobalLock(medium.hGlobal));
    assert(files && files->cItems == 2);
    assert(files->fgd[0].nFileSizeLow == 9 && (files->fgd[0].dwFlags & FD_FILESIZE));
    assert(!(files->fgd[1].dwFlags & FD_FILESIZE));
    assert(std::wcscmp(files->fgd[0].cFileName, L"report.pdf") == 0);
    assert(std::wcscmp(files->fgd[1].cFileName, L"report (2).pdf") == 0);
    GlobalUnlock(medium.hGlobal);
    ReleaseStgMedium(&medium);
    assert(!state.requests && !state.writes);
    if (accept) {
        IDataObjectAsyncCapability *async = nullptr;
        assert(object->QueryInterface(IID_PPV_ARGS(&async)) == S_OK);
        BOOL active = FALSE;
        assert(async->GetAsyncMode(&active) == S_OK && active);
        assert(async->InOperation(&active) == S_OK && !active);
        assert(async->StartOperation(nullptr) == S_OK);
        assert(async->InOperation(&active) == S_OK && active);
        for (int repeat = 0; repeat < 2; ++repeat) {
            assert(object->GetData(&contents, &medium) == S_OK && medium.tymed == TYMED_ISTREAM);
            char body[9] = {};
            ULONG n = 0;
            assert(SUCCEEDED(medium.pstm->Read(body, 9, &n)) && n == 9 && !std::memcmp(body, "hello PDF", 9));
            ReleaseStgMedium(&medium);
        }
        assert(state.writes == 1);
        contents.lindex = 1;
        assert(object->GetData(&contents, &medium) == E_FAIL);
        contents.lindex = 2;
        assert(object->GetData(&contents, &medium) == DV_E_LINDEX);
        assert(async->EndOperation(S_OK, nullptr, 0) == S_OK);
        assert(async->InOperation(&active) == S_OK && !active);
        async->Release();
    }
    object->Release();
    assert(!state.retained && !state.temp[0] && state.cleaned >= 1);
    if (!accept) assert(!state.requests && !state.writes);
}
} // namespace

int main() {
    assert(SUCCEEDED(OleInitialize(nullptr)));
    IDataObject *base = rune_drag::emptySource();
    assert(base);
    check(base, false);
    check(base, true);
    base->Release();
    OleUninitialize();
    std::puts("OLE promised descriptors, streams, errors and cancellation passed");
    return 0;
}
