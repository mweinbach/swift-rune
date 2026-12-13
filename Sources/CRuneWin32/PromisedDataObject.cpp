#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <shldisp.h>
#include <shlwapi.h>
#include <cstring>
#include <memory>
#include <new>
#include <vector>
#include "RuneDragSource.h"

namespace {
struct Formats {
    CLIPFORMAT descriptors = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"FileGroupDescriptorW"));
    CLIPFORMAT contents = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"FileContents"));
    CLIPFORMAT marker = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"Rune.PromisedFiles"));

    bool owns(CLIPFORMAT format) const {
        return format == descriptors || format == contents || format == marker;
    }
};

const Formats &formats() {
    static const Formats value;
    return value;
}

struct PromiseObject final : IDataObject, IDataObjectAsyncCapability {
    LONG references = 1;
    LONG asynchronous = TRUE;
    LONG operating = FALSE;
    IDataObject *base;
    RuneWinDragProvider provider;

    PromiseObject(IDataObject *data, const RuneWinDragProvider &source) : base(data), provider(source) {
        base->AddRef();
        provider.retain(provider.context);
    }

    ~PromiseObject() {
        // A FileContents stream may have prevented cleanup during EndOperation.
        provider.cleanup(provider.context);
        provider.release(provider.context);
        base->Release();
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == IID_IUnknown || iid == IID_IDataObject) *out = static_cast<IDataObject *>(this);
        else if (iid == __uuidof(IDataObjectAsyncCapability)) *out = static_cast<IDataObjectAsyncCapability *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG remaining = InterlockedDecrement(&references);
        if (!remaining) delete this;
        return remaining;
    }

    HRESULT makeDescriptors(STGMEDIUM *out) {
        SIZE_T bytes = sizeof(UINT) + provider.count * sizeof(FILEDESCRIPTORW);
        auto global = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes);
        if (!global) return E_OUTOFMEMORY;
        auto group = static_cast<FILEGROUPDESCRIPTORW *>(GlobalLock(global));
        if (!group) { GlobalFree(global); return E_OUTOFMEMORY; }
        group->cItems = provider.count;
        for (UINT i = 0; i < provider.count; ++i) {
            auto &entry = group->fgd[i];
            uint64_t size = 0;
            LONG supplied = provider.descriptor(provider.context, i,
                                               reinterpret_cast<uint16_t *>(entry.cFileName), MAX_PATH, &size);
            if (supplied < 0) {
                GlobalUnlock(global);
                GlobalFree(global);
                return E_FAIL;
            }
            entry.dwFlags = FD_ATTRIBUTES | FD_PROGRESSUI | 0x80000000u; // FD_UNICODE
            entry.dwFileAttributes = FILE_ATTRIBUTE_NORMAL;
            if (supplied > 0) {
                entry.dwFlags |= FD_FILESIZE;
                entry.nFileSizeHigh = static_cast<DWORD>(size >> 32);
                entry.nFileSizeLow = static_cast<DWORD>(size);
            }
        }
        GlobalUnlock(global);
        out->tymed = TYMED_HGLOBAL;
        out->hGlobal = global;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetData(FORMATETC *request, STGMEDIUM *out) override {
        if (!request || !out) return E_INVALIDARG;
        const auto &fmt = formats();
        if (!fmt.owns(request->cfFormat)) return base->GetData(request, out);
        *out = {};
        HRESULT hr = QueryGetData(request);
        if (FAILED(hr)) return hr;
        if (request->cfFormat == fmt.descriptors) return makeDescriptors(out);
        if (request->cfFormat == fmt.marker) {
            out->hGlobal = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, 1);
            if (!out->hGlobal) return E_OUTOFMEMORY;
            out->tymed = TYMED_HGLOBAL;
            return S_OK;
        }
        if (request->lindex == -1 && provider.count != 1) return DV_E_LINDEX;
        UINT index = request->lindex == -1 ? 0 : static_cast<UINT>(request->lindex);
        std::unique_ptr<uint16_t[]> path(new (std::nothrow) uint16_t[32768]);
        if (!path) return E_OUTOFMEMORY;
        if (!provider.materialize(provider.context, index, path.get(), 32768)) return E_FAIL;
        IStream *stream = nullptr;
        hr = SHCreateStreamOnFileEx(reinterpret_cast<const wchar_t *>(path.get()), STGM_READ | STGM_SHARE_DENY_WRITE,
                                    FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &stream);
        if (FAILED(hr)) return hr;
        out->tymed = TYMED_ISTREAM;
        out->pstm = stream;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *request) override {
        if (!request) return E_INVALIDARG;
        const auto &fmt = formats();
        if (!fmt.owns(request->cfFormat)) return base->QueryGetData(request);
        if (request->dwAspect != DVASPECT_CONTENT) return DV_E_DVASPECT;
        if (request->cfFormat == fmt.contents) {
            if (request->lindex != -1 && static_cast<UINT>(request->lindex) >= provider.count) return DV_E_LINDEX;
            return request->tymed & TYMED_ISTREAM ? S_OK : DV_E_TYMED;
        }
        if (request->lindex != -1) return DV_E_LINDEX;
        return request->tymed & TYMED_HGLOBAL ? S_OK : DV_E_TYMED;
    }

    HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction, IEnumFORMATETC **out) override {
        if (!out) return E_POINTER;
        if (direction != DATADIR_GET) return base->EnumFormatEtc(direction, out);
        *out = nullptr;
        const auto &fmt = formats();
        IEnumFORMATETC *enumerator = nullptr;
        try {
            std::vector<FORMATETC> values = {
                {fmt.descriptors, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL},
                {fmt.contents, nullptr, DVASPECT_CONTENT, -1, TYMED_ISTREAM}
            };
            if (SUCCEEDED(base->EnumFormatEtc(direction, &enumerator)) && enumerator) {
                FORMATETC value{};
                ULONG count = 0;
                while (enumerator->Next(1, &value, &count) == S_OK && count == 1) {
                    if (value.ptd) { CoTaskMemFree(value.ptd); value.ptd = nullptr; }
                    if (!fmt.owns(value.cfFormat)) values.push_back(value);
                }
                enumerator->Release();
                enumerator = nullptr;
            }
            return SHCreateStdEnumFmtEtc(static_cast<UINT>(values.size()), values.data(), out);
        } catch (...) {
            if (enumerator) enumerator->Release();
            return E_OUTOFMEMORY;
        }
    }

    HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *fmt, STGMEDIUM *out) override {
        return base->GetDataHere(fmt, out);
    }
    HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *in, FORMATETC *out) override {
        return base->GetCanonicalFormatEtc(in, out);
    }
    HRESULT STDMETHODCALLTYPE SetData(FORMATETC *fmt, STGMEDIUM *value, BOOL release) override {
        return base->SetData(fmt, value, release);
    }
    HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *fmt, DWORD flags, IAdviseSink *sink, DWORD *id) override {
        return base->DAdvise(fmt, flags, sink, id);
    }
    HRESULT STDMETHODCALLTYPE DUnadvise(DWORD id) override { return base->DUnadvise(id); }
    HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **out) override { return base->EnumDAdvise(out); }

    HRESULT STDMETHODCALLTYPE SetAsyncMode(BOOL enabled) override {
        InterlockedExchange(&asynchronous, enabled != FALSE);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetAsyncMode(BOOL *enabled) override {
        if (!enabled) return E_POINTER;
        *enabled = InterlockedCompareExchange(&asynchronous, FALSE, FALSE);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE StartOperation(IBindCtx *) override {
        InterlockedExchange(&operating, TRUE);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE InOperation(BOOL *active) override {
        if (!active) return E_POINTER;
        *active = InterlockedCompareExchange(&operating, FALSE, FALSE);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE EndOperation(HRESULT, IBindCtx *, DWORD) override {
        InterlockedExchange(&operating, FALSE);
        provider.cleanup(provider.context);
        return S_OK;
    }
};
} // namespace

IDataObject *rune_win_promised_files(IDataObject *data, const RuneWinDragProvider &provider) {
    const auto &fmt = formats();
    if (!data || !provider.count || !provider.context || !provider.retain || !provider.release ||
        !provider.descriptor || !provider.materialize || !provider.cleanup ||
        !fmt.descriptors || !fmt.contents || !fmt.marker) return nullptr;
    return new (std::nothrow) PromiseObject(data, provider);
}
#endif
