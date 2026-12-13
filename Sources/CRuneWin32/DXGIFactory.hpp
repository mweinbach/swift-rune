#pragma once

#ifdef _WIN32
#include <windows.h>
#include <dxgi.h>
#include <wrl/client.h>
#include "SystemLibrary.hpp"
#include <mutex>

// Display discovery, presentation and GPU texture sharing see a single
// adapter topology. DXGI invalidates a factory when that topology changes.
// The old factory stays alive for clients already enumerating its adapters.
namespace RuneDXGIFactory {
using Factory = Microsoft::WRL::ComPtr<IDXGIFactory1>;

inline HRESULT current(Factory &result) {
    using Create = HRESULT (WINAPI *)(REFIID, void **);
    static const Create create = []() -> Create {
        HMODULE library = RuneSystemLibrary::load(L"dxgi.dll");
        return library ? reinterpret_cast<Create>(GetProcAddress(library, "CreateDXGIFactory1")) : nullptr;
    }();
    if (!create) return E_NOINTERFACE;

    static std::mutex lock;
    static Factory cached;
    Factory seen;
    {
        std::lock_guard<std::mutex> guard(lock);
        seen = cached;
    }
    if (seen && seen->IsCurrent()) {
        result.Swap(seen);
        return S_OK;
    }

    // Avoid calling drivers or releasing the last COM reference under
    // the cache lock. If another thread refreshed first, use its result.
    Factory fresh;
    HRESULT hr = create(IID_PPV_ARGS(&fresh));
    if (FAILED(hr)) return hr;
    if (!fresh) return E_UNEXPECTED;
    Factory next;
    {
        std::lock_guard<std::mutex> guard(lock);
        if (cached.Get() == seen.Get()) cached.Swap(fresh);
        next = cached;
    }
    result.Swap(next);
    return S_OK;
}
} // namespace RuneDXGIFactory
#endif
