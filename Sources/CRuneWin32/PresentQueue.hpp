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

// One flip-sequential surface. The UI thread owns this object. A registered wait can
// only post its wake message; it never draws or touches any COM object.
class RunePresentQueue {
    using Chain = Microsoft::WRL::ComPtr<IDXGISwapChain2>;
    // Declared before `chain`/`context` so C++ reverse destruction drops swap-chain surfaces
    // before DirectComposition visual/target/device (#2957).
    Microsoft::WRL::ComPtr<IDCompositionDevice> composition;
    Microsoft::WRL::ComPtr<IDCompositionTarget> target;
    Microsoft::WRL::ComPtr<IDCompositionVisual> visual;
    Chain chain;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
    Microsoft::WRL::ComPtr<ID3D11Query> firstCopy;
    HWND owner = nullptr, child = nullptr;
    HANDLE slot = nullptr;
    PTP_WAIT wait = nullptr;
    UINT wake = 0;
    ULONG_PTR token = 0;
    bool owed = false, full = true, committed = false, topmost = false, waiting = false, childVisible = false;
    // Swap-chain slot backpressure across wait timeouts (`window/win32/slot.rs`, b2b3ced72;
    // pure model: Rune `Win32FrameSlot`). `outcome` is written by the thread-pool callback.
    // `probing` marks a granted fallback probe draw; `timeouts` counts 100 ms waits that timed
    // out for the queued frame; `probes` counts consecutive unconfirmed probe draws.
    bool probing = false;
    UINT timeouts = 0, probes = 0;
    volatile LONG outcome = 0;
    UINT width = 0, height = 0;
    void clearSlot();
    void cancelWait();
    HRESULT openComposition(ID3D11Device *device, IDXGIDevice *dxgi, IDXGISwapChain1 *surface, bool compositionTopmost);
    HRESULT reveal();
    static VOID CALLBACK notify(PTP_CALLBACK_INSTANCE instance, PVOID arg, PTP_WAIT wait, TP_WAIT_RESULT result);
public:
    RunePresentQueue() = default;
    RunePresentQueue(const RunePresentQueue&) = delete;
    RunePresentQueue &operator=(const RunePresentQueue&) = delete;
    ~RunePresentQueue();
    HRESULT open(HWND window, UINT wakeMessage, ID3D11Device *device, UINT w, UINT h, bool overGdi = false, bool compositionTopmost = false);
    HRESULT resize(UINT w, UINT h);
    bool needsWholeFrame() const { return full; }
    void hide();
    bool take();
    // 0 stale wake, 1 signalled (draw), 2 timed out (re-check liveness, stays owed), 3 probe draw.
    int awakened(ULONG_PTR messageToken);
    HRESULT present(ID3D11Texture2D *source, const RECT *dirty, UINT count);
};
#endif
