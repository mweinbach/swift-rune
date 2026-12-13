#pragma once
#ifdef _WIN32
#include <atomic>
#include <windows.h>
#include <d3d11_4.h>
#include <d3d12.h>
#include <wrl/client.h>
#include "include/RuneSharedTexture.h"

// One owner for the NT kernel handle and the resource opened on the most
// recent consumer device. The decoder's four reusable slots hold one
// reference apiece. A second reference keeps a slot out of the idle ring.
struct RuneWinSharedHandle {
    explicit RuneWinSharedHandle(HANDLE raw) : value(raw) {}
    ~RuneWinSharedHandle() {
        if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value);
        delete[] name;
    }
    RuneWinSharedHandle(const RuneWinSharedHandle &) = delete;
    RuneWinSharedHandle &operator=(const RuneWinSharedHandle &) = delete;
    HANDLE value;
    uint16_t *name = nullptr;
    std::atomic<uint32_t> refs{1};
    Microsoft::WRL::ComPtr<ID3D11Texture2D> producer;
    Microsoft::WRL::ComPtr<ID3D11Fence> timeline;
    // Accessed under the consumer's device lock.
    Microsoft::WRL::ComPtr<ID3D11Device1> openedOn;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
    Microsoft::WRL::ComPtr<ID3D11Fence> fence;

    void setDevice(ID3D11Device1 *device) {
        if (device == openedOn.Get()) return;
        texture.Reset();
        fence.Reset();
        openedOn = device;
    }

    RuneWinSharedHandle *retain() {
        refs.fetch_add(1, std::memory_order_relaxed);
        return this;
    }
};

inline bool rune_win_shared_format(DXGI_FORMAT format) {
    return format == DXGI_FORMAT_B8G8R8A8_UNORM || format == DXGI_FORMAT_R16G16B16A16_FLOAT ||
           format == DXGI_FORMAT_NV12 || format == DXGI_FORMAT_P010;
}

inline bool rune_win_shared_planar(DXGI_FORMAT format) {
    return format == DXGI_FORMAT_NV12 || format == DXGI_FORMAT_P010;
}

inline bool rune_win_shared_size(uint32_t width, uint32_t height, DXGI_FORMAT format) {
    return width > 0 && width <= 16384 && height > 0 && height <= 16384 &&
           rune_win_shared_format(format) && (!rune_win_shared_planar(format) || ((width | height) & 1u) == 0);
}
#endif
