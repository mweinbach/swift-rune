#pragma once

#ifdef _WIN32
#include <d3d12.h>
#include <wrl/client.h>

// This private fence is never submitted to a queue. D3D12 signals every
// device fence to UINT64_MAX on removal, so a read is sufficient. Failure
// to acquire a watcher leaves the normal device operation as the check.
class RuneD3D12Removal {
    Microsoft::WRL::ComPtr<ID3D12Fence> fence;
public:
    void watch(ID3D12Device *device) {
        fence.Reset();
        if (device && FAILED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence))))
            fence.Reset();
    }

    bool removed() const { return fence && fence->GetCompletedValue() == UINT64_MAX; }
};
#endif
