#pragma once
#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dxgi1_3.h>
#include <wrl/client.h>
#include "FrameSlot.hpp"
#include "FrameIdleWait.hpp"

// One flip-sequential surface. The UI thread owns this object. A registered wait can
// only post its wake message; it never draws or touches any COM object.
class RunePresentQueue {
    using Chain = Microsoft::WRL::ComPtr<IDXGISwapChain2>;
    // Declared before `chain`/`context` so C++ reverse destruction drops swap-chain surfaces
    // before DirectComposition visual/target/device (#2957).
    Microsoft::WRL::ComPtr<IDCompositionDevice> composition;
    Microsoft::WRL::ComPtr<IDCompositionTarget> target;
    Microsoft::WRL::ComPtr<IDCompositionVisual> root, visual;
    Chain chain;
    // During an opted-in live resize the same D3D11 device copies the
    // interop surface into a single-buffer, copy-model HWND swap chain.
    Microsoft::WRL::ComPtr<IDXGISwapChain1> drag;
    UINT dragWidth = 0, dragHeight = 0;
    bool dragging = false, dragDetached = false;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
    Microsoft::WRL::ComPtr<ID3D11Query> copyComplete;
    RuneFrameIdleWait idleWait;
    HRESULT copyStatus = S_OK;
    HWND owner = nullptr, child = nullptr;
    HANDLE slot = nullptr;
    RuneWinFrameSlot frameSlot;
    UINT preservingBuffers = 0;
    bool full = true, committed = false, topmost = false, childVisible = false;
    UINT width = 0, height = 0;
    HRESULT openComposition(ID3D11Device *device, IDXGIDevice *dxgi, IDXGISwapChain1 *surface, bool compositionTopmost);
    HRESULT reveal();
    HRESULT waitLive();
public:
    IDCompositionDevice *videoDevice() const { return composition.Get(); }
    IDCompositionVisual *videoRoot() const { return root.Get(); }
    IDCompositionVisual *uiVisual() const { return visual.Get(); }
    IDXGISwapChain2 *statisticsChain() const { return chain.Get(); }
    HRESULT setTopmost(bool enabled);
    RunePresentQueue() = default;
    RunePresentQueue(const RunePresentQueue&) = delete;
    RunePresentQueue &operator=(const RunePresentQueue&) = delete;
    ~RunePresentQueue();
    HRESULT open(HWND window, UINT wakeMessage, ID3D11Device *device, UINT w, UINT h, bool overGdi = false, bool compositionTopmost = false, bool transparent = false);
    HRESULT resize(UINT w, UINT h);
    bool canDrag() const { return target && composition && (committed || dragDetached); }
    bool dragActive() const { return dragging; }
    HRESULT beginDrag(UINT w, UINT h);
    HRESULT resizeDrag(UINT w, UINT h);
    HRESULT presentDrag(ID3D11Texture2D *source);
    HRESULT detachDrag();
    HRESULT attachDrag();
    void endDrag();
    void releaseDrag();
    UINT copyRingBuffers() const { return needsWholeFrame() ? 0 : preservingBuffers; }
    bool needsWholeFrame() const { return full || dragging; }
    void hide();
    bool take() { return frameSlot.take(slot); }
    bool armAfterPresent() { return dragging || frameSlot.armAfterPresent(slot); }
    int awakened(ULONG_PTR ticket) { return frameSlot.cameBack(ticket); }
    HRESULT present(ID3D11Texture2D *source, const RECT *dirty, UINT count, bool vsync = true,
                    const RECT *copies = nullptr, UINT copyCount = 0);
};
#endif
