#ifdef _WIN32
#include "PresentQueue.hpp"
#include "DCompHandover.hpp"
#include <dwmapi.h>
#include "include/CRuneWin32.h"

int32_t rune_win_composition_frame(uint64_t *frame) {
    DWM_TIMING_INFO timing = {};
    timing.cbSize = sizeof(timing);
    if (!frame || FAILED(DwmGetCompositionTimingInfo(nullptr, &timing))) return 0;
    *frame = timing.cFrame;
    return 1;
}

// The ordinary flip surface stays attached while the first two compositor
// frames sample the HWND. Detaching early can flash uninitialized pixels.
HRESULT RunePresentQueue::beginDrag(UINT w, UINT h) {
    using Microsoft::WRL::ComPtr;
    if (!canDrag() || drag || !w || !h || !committed) return E_UNEXPECTED;
    ComPtr<ID3D11Device> device;
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory2> factory;
    context->GetDevice(&device);
    HRESULT hr = device.As(&dxgi);
    if (FAILED(hr)) return hr;
    if (FAILED(hr = dxgi->GetAdapter(&adapter))) return hr;
    if (FAILED(hr = adapter->GetParent(IID_PPV_ARGS(&factory)))) return hr;
    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = w;
    desc.Height = h;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 1;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    if (FAILED(hr = factory->CreateSwapChainForHwnd(device.Get(), owner, &desc, nullptr, nullptr, &drag))) return hr;
    factory->MakeWindowAssociation(owner, DXGI_MWA_NO_ALT_ENTER);
    frameSlot.reset();
    dragWidth = w;
    dragHeight = h;
    dragging = true;
    full = true;
    return S_OK;
}

HRESULT RunePresentQueue::resizeDrag(UINT w, UINT h) {
    if (!dragging || !w || !h) return E_INVALIDARG;
    if (dragWidth == w && dragHeight == h) return S_OK;
    HRESULT hr = drag->ResizeBuffers(1, w, h, DXGI_FORMAT_R8G8B8A8_UNORM, 0);
    if (SUCCEEDED(hr)) {
        dragWidth = w;
        dragHeight = h;
    }
    return hr;
}

HRESULT RunePresentQueue::presentDrag(ID3D11Texture2D *source) {
    if (!dragging || !source) return E_INVALIDARG;
    // The interop lock already serialized WGL and this D3D11 context.
    // No cross-device fence or CPU readback is needed.
    Microsoft::WRL::ComPtr<ID3D11Texture2D> back;
    HRESULT hr = drag->GetBuffer(0, IID_PPV_ARGS(&back));
    if (FAILED(hr)) return hr;
    context->CopyResource(back.Get(), source);
    back.Reset();
    return drag->Present(0, 0);
}

HRESULT RunePresentQueue::detachDrag() {
    if (!dragging || !committed || !target) return E_UNEXPECTED;
    HRESULT hr = target->SetRoot(nullptr);
    if (FAILED(hr)) return hr;
    if (FAILED(hr = RuneDComp::commitAndWait(composition.Get()))) {
        if (SUCCEEDED(target->SetRoot(root.Get()))) (void)composition->Commit();
        return hr;
    }
    committed = false;
    dragDetached = true;
    return S_OK;
}

void RunePresentQueue::endDrag() {
    dragging = false;
    // The normal flip chain may be many frames behind. Its first post-drag
    // frame must replace the whole surface, even at the original size.
    full = true;
}

HRESULT RunePresentQueue::attachDrag() {
    if (!dragDetached) return S_OK;
    HRESULT hr = waitLive();
    if (FAILED(hr)) return hr;
    hr = target->SetRoot(root.Get());
    if (FAILED(hr)) return hr;
    if (FAILED(hr = RuneDComp::commitAndWait(composition.Get()))) {
        if (SUCCEEDED(target->SetRoot(nullptr))) (void)composition->Commit();
        return hr;
    }
    committed = true;
    dragDetached = false;
    return S_OK;
}

void RunePresentQueue::releaseDrag() {
    if (dragging) endDrag();
    drag.Reset();
    dragWidth = dragHeight = 0;
}
#endif
