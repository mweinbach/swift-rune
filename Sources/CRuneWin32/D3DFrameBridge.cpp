#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include "SharedTextureInternal.hpp"
#include <dxgi1_2.h>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <new>

using Microsoft::WRL::ComPtr;

namespace {
void error(char *out, size_t capacity, const char *message, HRESULT hr = E_INVALIDARG) {
    if (out && capacity) std::snprintf(out, capacity, "%s (HRESULT 0x%08lx)", message, (unsigned long)hr);
}

RuneWinSharedHandle *owned(HANDLE raw, char *out, size_t capacity) {
    auto handle = rune_win_handle_open(raw, 1, out, capacity);
    if (!handle && raw && raw != INVALID_HANDLE_VALUE) CloseHandle(raw);
    return handle;
}

RuneWinSharedHandle *share11(ID3D11Texture2D *texture, char *out, size_t capacity) {
    D3D11_TEXTURE2D_DESC desc{};
    texture->GetDesc(&desc);
    if (!(desc.MiscFlags & D3D11_RESOURCE_MISC_SHARED_NTHANDLE)) {
        error(out, capacity, "D3D11 texture must be shared with an NT handle or copied through D3D11FrameBridge");
        return nullptr;
    }
    ComPtr<IDXGIResource1> resource;
    HRESULT hr = texture->QueryInterface(IID_PPV_ARGS(&resource));
    HANDLE raw = nullptr;
    if (SUCCEEDED(hr)) hr = resource->CreateSharedHandle(nullptr, DXGI_SHARED_RESOURCE_READ, nullptr, &raw);
    if (FAILED(hr)) { error(out, capacity, "share D3D11 texture", hr); return nullptr; }
    auto handle = owned(raw, out, capacity);
    if (handle) handle->producer = texture;
    return handle;
}

RuneWinSharedHandle *share12(ID3D12Resource *texture, char *out, size_t capacity) {
    ComPtr<ID3D12Device> device;
    HRESULT hr = texture->GetDevice(IID_PPV_ARGS(&device));
    HANDLE raw = nullptr;
    if (SUCCEEDED(hr)) hr = device->CreateSharedHandle(texture, nullptr, GENERIC_ALL, nullptr, &raw);
    if (FAILED(hr)) { error(out, capacity, "share D3D12 resource", hr); return nullptr; }
    return owned(raw, out, capacity);
}
} // namespace

RuneWinSharedHandle *rune_win_handle_open(void *raw, int take, char *out, size_t capacity) {
    if (!raw || raw == INVALID_HANDLE_VALUE) { error(out, capacity, "invalid shared handle"); return nullptr; }
    HANDLE handle = raw;
    if (!take && !DuplicateHandle(GetCurrentProcess(), raw, GetCurrentProcess(), &handle,
                                  0, FALSE, DUPLICATE_SAME_ACCESS)) {
        error(out, capacity, "duplicate NT shared handle", HRESULT_FROM_WIN32(GetLastError()));
        return nullptr;
    }
    auto managed = new(std::nothrow) RuneWinSharedHandle(handle);
    if (!managed) {
        if (!take) CloseHandle(handle);
        error(out, capacity, "allocate NT shared handle", E_OUTOFMEMORY);
    }
    return managed;
}

RuneWinSharedHandle *rune_win_handle_named(const uint16_t *name) {
    if (!name || !*name) return nullptr;
    const size_t len = std::wcslen(reinterpret_cast<const wchar_t *>(name));
    auto result = new(std::nothrow) RuneWinSharedHandle(nullptr);
    if (result) {
        result->name = new(std::nothrow) uint16_t[len + 1];
        if (!result->name) { delete result; return nullptr; }
        std::memcpy(result->name, name, (len + 1) * sizeof(uint16_t));
    }
    return result;
}

void rune_win_handle_drop(RuneWinSharedHandle *handle) {
    if (handle && handle->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) delete handle;
}

int rune_win_describe_texture(void *pointer, int d3d12, RuneWinTextureDesc *desc, char *out, size_t capacity) {
    if (!pointer || !desc) { error(out, capacity, "null D3D texture"); return 0; }
    if (d3d12) {
        auto texture = static_cast<ID3D12Resource *>(pointer);
        auto info = texture->GetDesc();
        if (info.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D || info.Width > UINT32_MAX) {
            error(out, capacity, "expected a 2D D3D12 texture");
            return 0;
        }
        *desc = { (uint32_t)info.Width, info.Height, info.DepthOrArraySize, info.MipLevels,
                  info.SampleDesc.Count, (int32_t)info.Format };
    } else {
        D3D11_TEXTURE2D_DESC info{};
        static_cast<ID3D11Texture2D *>(pointer)->GetDesc(&info);
        *desc = { info.Width, info.Height, info.ArraySize, info.MipLevels, info.SampleDesc.Count, (int32_t)info.Format };
    }
    return 1;
}

RuneWinSharedHandle *rune_win_share_texture(void *texture, int d3d12, char *out, size_t capacity) {
    RuneWinTextureDesc desc{};
    if (!rune_win_describe_texture(texture, d3d12, &desc, out, capacity)) return nullptr;
    if (!rune_win_shared_size(desc.width, desc.height, (DXGI_FORMAT)desc.dxgi_format) ||
        !desc.array_size || desc.mip_levels != 1 || desc.sample_count != 1) {
        error(out, capacity, "invalid shared texture descriptor");
        return nullptr;
    }
    return d3d12 ? share12(static_cast<ID3D12Resource *>(texture), out, capacity)
                 : share11(static_cast<ID3D11Texture2D *>(texture), out, capacity);
}

struct RuneWinD3D11Bridge {
    ComPtr<ID3D11Device> device;
    RuneWinSharedHandle *fence = nullptr;
    uint64_t next = 0;
    static constexpr uint32_t maxSlots = 4;
    RuneWinSharedHandle *slots[maxSlots]{};
    uint32_t count = 0, width = 0, height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;

    ~RuneWinD3D11Bridge() {
        rune_win_bridge_clear(this);
        rune_win_handle_drop(fence);
    }

    RuneWinSharedHandle *acquire(UINT w, UINT h, DXGI_FORMAT fmt, char *out, size_t capacity) {
        if (width != w || height != h || format != fmt) {
            rune_win_bridge_clear(this);
            width = w;
            height = h;
            format = fmt;
        }
        for (uint32_t i = 0; i < count; ++i) {
            RuneWinSharedHandle *slot = slots[i];
            if (slot->refs.load(std::memory_order_acquire) != 1) continue;
            for (uint32_t j = i + 1; j < count; ++j) slots[j - 1] = slots[j];
            slots[count - 1] = slot;
            return slot->retain();
        }
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width = width;
        desc.Height = height;
        desc.Format = format;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.SampleDesc.Count = 1;
        desc.Usage = D3D11_USAGE_DEFAULT;
        desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED | D3D11_RESOURCE_MISC_SHARED_NTHANDLE;
        ComPtr<ID3D11Texture2D> image;
        HRESULT hr = device->CreateTexture2D(&desc, nullptr, &image);
        if (FAILED(hr)) { error(out, capacity, "allocate shared D3D11 bridge slot", hr); return nullptr; }
        auto result = share11(image.Get(), out, capacity);
        if (result && count < maxSlots) slots[count++] = result->retain();
        return result;
    }
};

RuneWinD3D11Bridge *rune_win_bridge_create(void *pointer, char *out, size_t capacity) {
    if (!pointer) { error(out, capacity, "null D3D11 device"); return nullptr; }
    auto device = static_cast<ID3D11Device *>(pointer);
    ComPtr<ID3D11Device5> dev5;
    ComPtr<ID3D11Fence> signal;
    HRESULT hr = device->QueryInterface(IID_PPV_ARGS(&dev5));
    if (SUCCEEDED(hr)) hr = dev5->CreateFence(0, D3D11_FENCE_FLAG_SHARED, IID_PPV_ARGS(&signal));
    if (FAILED(hr)) { error(out, capacity, "D3D11FrameBridge requires D3D11 shared fences", hr); return nullptr; }
    HANDLE raw = nullptr;
    hr = signal->CreateSharedHandle(nullptr, GENERIC_ALL, nullptr, &raw);
    if (FAILED(hr)) { error(out, capacity, "share D3D11 bridge fence", hr); return nullptr; }
    auto handle = owned(raw, out, capacity);
    if (!handle) return nullptr;
    auto bridge = new(std::nothrow) RuneWinD3D11Bridge();
    if (!bridge) {
        rune_win_handle_drop(handle);
        error(out, capacity, "allocate D3D11 frame bridge", E_OUTOFMEMORY);
        return nullptr;
    }
    handle->timeline = signal;
    bridge->device = device;
    bridge->fence = handle;
    return bridge;
}

void rune_win_bridge_destroy(RuneWinD3D11Bridge *bridge) { delete bridge; }

void rune_win_bridge_clear(RuneWinD3D11Bridge *bridge) {
    if (bridge) while (bridge->count) rune_win_handle_drop(bridge->slots[--bridge->count]);
}

uint32_t rune_win_bridge_count(const RuneWinD3D11Bridge *bridge) { return bridge ? bridge->count : 0; }

RuneWinSharedHandle *rune_win_bridge_import(RuneWinD3D11Bridge *bridge, void *queue, void *pointer,
                                            uint32_t slice, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                            RuneWinSharedHandle **fence, uint64_t *value, char *out, size_t capacity) {
    if (!bridge || !queue || !pointer || !fence || !value || bridge->next == UINT64_MAX) {
        error(out, capacity, "invalid or exhausted D3D11 bridge");
        return nullptr;
    }
    auto context = static_cast<ID3D11DeviceContext *>(queue);
    auto source = static_cast<ID3D11Texture2D *>(pointer);
    ComPtr<ID3D11Device> sourceDevice, contextDevice;
    source->GetDevice(&sourceDevice);
    context->GetDevice(&contextDevice);
    if (bridge->device.Get() != sourceDevice.Get() || bridge->device.Get() != contextDevice.Get() ||
        context->GetType() != D3D11_DEVICE_CONTEXT_IMMEDIATE) {
        error(out, capacity, "D3D11 bridge requires a texture and immediate context on the same device");
        return nullptr;
    }
    ComPtr<ID3D11DeviceContext4> ctx4;
    HRESULT hr = context->QueryInterface(IID_PPV_ARGS(&ctx4));
    if (FAILED(hr)) { error(out, capacity, "query D3D11 bridge context", hr); return nullptr; }
    D3D11_TEXTURE2D_DESC desc{};
    source->GetDesc(&desc);
    if (!rune_win_shared_size(desc.Width, desc.Height, desc.Format) || !rune_win_shared_size(w, h, desc.Format) ||
        !desc.MipLevels || desc.SampleDesc.Count != 1 || slice >= desc.ArraySize || slice > UINT32_MAX / desc.MipLevels ||
        w > desc.Width || h > desc.Height || x > desc.Width - w || y > desc.Height - h ||
        (rune_win_shared_planar(desc.Format) && ((x | y) & 1u))) {
        error(out, capacity, "invalid D3D11 source slice or crop");
        return nullptr;
    }
    auto target = bridge->acquire(w, h, desc.Format, out, capacity);
    if (!target) return nullptr;
    D3D11_BOX box{x, y, 0, x + w, y + h, 1};
    ctx4->CopySubresourceRegion(target->producer.Get(), 0, 0, 0, 0, source, slice * desc.MipLevels, &box);
    hr = ctx4->Signal(bridge->fence->timeline.Get(), ++bridge->next);
    ctx4->Flush();
    if (FAILED(hr)) {
        rune_win_handle_drop(target);
        error(out, capacity, "signal D3D11 bridge fence", hr);
        return nullptr;
    }
    *value = bridge->next;
    *fence = bridge->fence->retain();
    return target;
}
#endif
