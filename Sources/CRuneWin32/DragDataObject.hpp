#ifndef RUNE_WIN_DRAG_DATA_OBJECT_HPP
#define RUNE_WIN_DRAG_DATA_OBJECT_HPP

#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <cstring>
#include <vector>
#include <new>

namespace rune_drag {

// Shell folder construction can fail for mixed roots, virtual paths, or a
// desktop with no Shell data object factory. Keep all supplied HGLOBAL formats
// available to OLE. Each successful GetData returns a freshly owned medium.
class LocalData final : public IDataObject {
    struct Entry {
        FORMATETC format;
        std::vector<unsigned char> data;
    };
    LONG references = 1;
    std::vector<Entry> entries;

    Entry *find(const FORMATETC &request) {
        for (auto &entry : entries)
            if (entry.format.cfFormat == request.cfFormat && entry.format.lindex == request.lindex)
                return &entry;
        return nullptr;
    }

public:
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != IID_IDataObject) return E_NOINTERFACE;
        *out = static_cast<IDataObject *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        auto remaining = InterlockedDecrement(&references);
        if (!remaining) delete this;
        return remaining;
    }
    HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *request) override {
        if (!request) return E_INVALIDARG;
        if (request->dwAspect != DVASPECT_CONTENT) return DV_E_DVASPECT;
        if (!(request->tymed & TYMED_HGLOBAL)) return DV_E_TYMED;
        return find(*request) ? S_OK : DV_E_FORMATETC;
    }
    HRESULT STDMETHODCALLTYPE GetData(FORMATETC *request, STGMEDIUM *out) override {
        if (!out) return E_POINTER;
        *out = {};
        HRESULT hr = QueryGetData(request);
        if (FAILED(hr)) return hr;
        const auto &bytes = find(*request)->data;
        HGLOBAL global = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes.size());
        if (!global) return E_OUTOFMEMORY;
        if (!bytes.empty()) {
            void *dst = GlobalLock(global);
            if (!dst) { GlobalFree(global); return E_OUTOFMEMORY; }
            std::memcpy(dst, bytes.data(), bytes.size());
            GlobalUnlock(global);
        }
        out->tymed = TYMED_HGLOBAL;
        out->hGlobal = global;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetData(FORMATETC *request, STGMEDIUM *input, BOOL take) override {
        if (!request || !input || !request->cfFormat) return E_INVALIDARG;
        if (request->dwAspect != DVASPECT_CONTENT) return DV_E_DVASPECT;
        if (!(request->tymed & TYMED_HGLOBAL) || input->tymed != TYMED_HGLOBAL || !input->hGlobal)
            return DV_E_TYMED;
        SetLastError(ERROR_SUCCESS);
        SIZE_T size = GlobalSize(input->hGlobal);
        if (!size && GetLastError() != ERROR_SUCCESS) return STG_E_INVALIDHANDLE;
        try {
            std::vector<unsigned char> bytes(size);
            if (size) {
                auto src = GlobalLock(input->hGlobal);
                if (!src) return STG_E_INVALIDHANDLE;
                std::memcpy(bytes.data(), src, size);
                GlobalUnlock(input->hGlobal);
            }
            if (auto entry = find(*request)) entry->data = std::move(bytes);
            else {
                FORMATETC format = {request->cfFormat, nullptr, DVASPECT_CONTENT, request->lindex, TYMED_HGLOBAL};
                entries.push_back({format, std::move(bytes)});
            }
        } catch (...) { return E_OUTOFMEMORY; }
        if (take) ReleaseStgMedium(input);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction, IEnumFORMATETC **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (direction != DATADIR_GET) return E_NOTIMPL;
        try {
            std::vector<FORMATETC> formats;
            formats.reserve(entries.size());
            for (const auto &entry : entries) formats.push_back(entry.format);
            return SHCreateStdEnumFmtEtc(static_cast<UINT>(formats.size()), formats.data(), out);
        } catch (...) { return E_OUTOFMEMORY; }
    }
    HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *, STGMEDIUM *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *, FORMATETC *out) override {
        if (out) out->ptd = nullptr;
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *, DWORD, IAdviseSink *, DWORD *) override {
        return OLE_E_ADVISENOTSUPPORTED;
    }
    HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override { return OLE_E_ADVISENOTSUPPORTED; }
    HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **) override { return OLE_E_ADVISENOTSUPPORTED; }
};
// Prefer the Shell implementation where present. Some Windows environments
// export SHCreateDataObject but return E_NOTIMPL even for an empty object.
inline IDataObject *emptySource() {
    IDataObject *object = nullptr;
    if (SUCCEEDED(SHCreateDataObject(nullptr, 0, nullptr, nullptr, IID_PPV_ARGS(&object))) && object) {
        return object;
    }
    return new (std::nothrow) LocalData;
}
} // namespace rune_drag
#endif
