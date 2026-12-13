#ifdef _WIN32
#include "PresentQueue.hpp"
#include "DCompHandover.hpp"
#include "SystemLibrary.hpp"
#include <climits>

namespace {
constexpr UINT swapFlags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
LRESULT CALLBACK presentationWindow(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCHITTEST) return HTTRANSPARENT;
    if (msg == WM_ERASEBKGND) return 1;
    return DefWindowProcW(hwnd, msg, wp, lp);
}

HWND makeChild(HWND owner, UINT width, UINT height) {
    // Flip-model and WGL presentation cannot alternate on one HWND. Keeping the DXGI
    // visual on a child lets a device loss return immediately to the parent's WGL surface.
    constexpr wchar_t name[] = L"RuneSwiftDXGIVisual";
    WNDCLASSW klass{};
    klass.lpfnWndProc = presentationWindow;
    klass.hInstance = GetModuleHandleW(nullptr);
    klass.lpszClassName = name;
    if (!RegisterClassW(&klass) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return nullptr;
    return CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_NOPARENTNOTIFY | WS_EX_TRANSPARENT, name, nullptr,
                           WS_CHILD | WS_DISABLED, 0, 0, width, height, owner, nullptr, klass.hInstance, nullptr);
}
}

HRESULT RunePresentQueue::openComposition(ID3D11Device *device, IDXGIDevice *dxgi, IDXGISwapChain1 *surface, bool compositionTopmost) {
    // Swap-chain visuals need no D3D rendering device. Prefer the desktop
    // entry point, retaining the older DXGI device path on older runtimes.
    (void)device;
    static HMODULE const library = RuneSystemLibrary::load(L"dcomp.dll");
    if (!library) return E_NOINTERFACE;
    using CreateDesktop = HRESULT (WINAPI *)(IUnknown *, REFIID, void **);
    static const auto createDesktop = reinterpret_cast<CreateDesktop>(
        GetProcAddress(library, "DCompositionCreateDevice2"));
    static const auto create = reinterpret_cast<decltype(&DCompositionCreateDevice)>(
        GetProcAddress(library, "DCompositionCreateDevice"));
    HRESULT hr = E_NOINTERFACE;
    if (createDesktop) hr = createDesktop(nullptr, IID_PPV_ARGS(&composition));
    if ((FAILED(hr) || !composition) && create) hr = create(dxgi, IID_PPV_ARGS(&composition));
    if (FAILED(hr) || !composition) return FAILED(hr) ? hr : E_NOINTERFACE;
    topmost = compositionTopmost;
    // The upper target belongs to promoted video or caller-requested compositionTopmost (#2970).
    // The lower target covers the GDI redirection surface in one transaction once ready.
    if (FAILED(hr = composition->CreateTargetForHwnd(owner, compositionTopmost ? TRUE : FALSE, &target))) return hr;
    if (FAILED(hr = composition->CreateVisual(&visual))) return hr;
    if (FAILED(hr = visual->SetContent(surface))) return hr;
    // Video visuals are siblings below the UI, so premultiplied holes can
    // reveal them without covering captions, controls or other later draws.
    if (FAILED(hr = composition->CreateVisual(&root))) return hr;
    if (FAILED(hr = root->AddVisual(visual.Get(), TRUE, nullptr))) return hr;
    if (FAILED(hr = target->SetRoot(root.Get()))) return hr;
    return S_OK;
}

HRESULT RunePresentQueue::open(HWND window, UINT wakeMessage, ID3D11Device *device, UINT w, UINT h, bool overGdi, bool compositionTopmost, bool transparent) {
    using Microsoft::WRL::ComPtr;
    if (w == 0 || h == 0) return E_INVALIDARG;
    owner = window;
    frameSlot.setWake(window, wakeMessage);
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory2> factory;
    HRESULT hr = device->QueryInterface(IID_PPV_ARGS(&dxgi));
    if (FAILED(hr)) return hr;
    if (FAILED(hr = dxgi->GetAdapter(&adapter))) return hr;
    if (FAILED(hr = adapter->GetParent(IID_PPV_ARGS(&factory)))) return hr;
    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = w;
    desc.Height = h;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    desc.AlphaMode = transparent ? DXGI_ALPHA_MODE_PREMULTIPLIED : DXGI_ALPHA_MODE_IGNORE;
    desc.Flags = swapFlags;
    ComPtr<IDXGISwapChain1> base;
    if (overGdi || transparent) {
        if (FAILED(hr = factory->CreateSwapChainForComposition(device, &desc, nullptr, &base))) return hr;
        if (FAILED(hr = openComposition(device, dxgi.Get(), base.Get(), compositionTopmost))) return hr;
    } else {
        child = makeChild(owner, w, h);
        if (!child) return HRESULT_FROM_WIN32(GetLastError());
        if (FAILED(hr = factory->CreateSwapChainForHwnd(device, child, &desc, nullptr, nullptr, &base))) return hr;
        factory->MakeWindowAssociation(owner, DXGI_MWA_NO_ALT_ENTER);
    }
    if (FAILED(hr = base.As(&chain))) return hr;
    // Only an actual sequential flip chain guarantees preservation. The
    // configured count alone is insufficient when an adapter substitutes it.
    DXGI_SWAP_CHAIN_DESC1 actual{};
    preservingBuffers = SUCCEEDED(chain->GetDesc1(&actual)) &&
        actual.SwapEffect == DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL &&
        actual.BufferCount >= 2 && actual.BufferCount <= 4 ? actual.BufferCount : 0;
    if (FAILED(hr = chain->SetMaximumFrameLatency(1))) return hr;
    slot = chain->GetFrameLatencyWaitableObject();
    if (!slot) return E_HANDLE;
    childVisible = false;
    device->GetImmediateContext(&context);
    D3D11_QUERY_DESC completed{D3D11_QUERY_EVENT, 0};
    if (FAILED(hr = device->CreateQuery(&completed, &copyComplete))) return hr;
    width = w;
    height = h;
    return S_OK;
}

RunePresentQueue::~RunePresentQueue() {
    frameSlot.reset();
    if (child) ShowWindow(child, SW_HIDE);
    if (slot) CloseHandle(slot);
    // Tear down DXGI swap-chain surfaces before detaching DirectComposition visual/target
    // and committing on drop (#2957).
    copyComplete.Reset();
    drag.Reset();
    context.Reset();
    chain.Reset();
    RuneDComp::teardown(visual.Get(), root.Get(), target.Get(), composition.Get());
    committed = false;
    visual.Reset();
    root.Reset();
    target.Reset();
    composition.Reset();
    if (child && IsWindow(child)) DestroyWindow(child);
}

HRESULT RunePresentQueue::setTopmost(bool enabled) {
    if (!composition || !owner || !target || !root || dragDetached) return E_UNEXPECTED;
    if (topmost == enabled) return S_OK;
    // Swap targets on the same device and keep the chain and visual tree
    // intact. A failed transaction leaves the presentation root attached
    // at its former level. Never reveal an uncommitted first GPU frame.
    Microsoft::WRL::ComPtr<IDCompositionTarget> next;
    HRESULT hr = composition->CreateTargetForHwnd(owner, enabled ? TRUE : FALSE, &next);
    if (FAILED(hr)) return hr;
    if (FAILED(hr = target->SetRoot(nullptr))) return hr;
    if (FAILED(hr = next->SetRoot(root.Get())) || (committed && FAILED(hr = composition->Commit()))) {
        next->SetRoot(nullptr);
        target->SetRoot(root.Get());
        if (committed) (void)composition->Commit();
        return hr;
    }
    target.Swap(next);
    topmost = enabled;
    return S_OK;
}

void RunePresentQueue::hide() {
    full = true;
    if (child) {
        ShowWindow(child, SW_HIDE);
        childVisible = false;
    }
    if (target && committed) {
        if (SUCCEEDED(target->SetRoot(nullptr)) && SUCCEEDED(composition->Commit())) committed = false;
    }
}

HRESULT RunePresentQueue::resize(UINT w, UINT h) {
    if (w == 0 || h == 0) return E_INVALIDARG;
    if (w == width && h == height) return S_OK;
    HRESULT hr = chain->ResizeBuffers(0, w, h, DXGI_FORMAT_UNKNOWN, swapFlags);
    if (FAILED(hr)) {
        frameSlot.reset();
        return hr;
    }
    HANDLE next = chain->GetFrameLatencyWaitableObject();
    if (!next) {
        frameSlot.reset();
        return E_HANDLE;
    }
    // A resize can keep the same swap-chain semaphore. Its reservation
    // belongs to the surface and remains valid across successful resizes.
    frameSlot.reconfigured(next);
    if (next != slot) {
        if (slot) CloseHandle(slot);
        slot = next;
    }
    if (child && !SetWindowPos(child, nullptr, 0, 0, w, h, SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER))
        return HRESULT_FROM_WIN32(GetLastError());
    width = w;
    height = h;
    full = true;
    return S_OK;
}

HRESULT RunePresentQueue::present(ID3D11Texture2D *source, const RECT *dirty, UINT count, bool vsync,
                                  const RECT *copies, UINT copyCount) {
    Microsoft::WRL::ComPtr<ID3D11Texture2D> back;
    HRESULT hr = chain->GetBuffer(0, IID_PPV_ARGS(&back));
    if (FAILED(hr)) return hr;
    DXGI_PRESENT_PARAMETERS parameters{};
    // The shared source is complete. Restore everything this back buffer
    // missed, but only notify DXGI about the current frame's damage.
    if (!full && count) {
        parameters.DirtyRectsCount = count;
        parameters.pDirtyRects = const_cast<RECT *>(dirty);
    }
    if (full || !count || !copies || !copyCount || !preservingBuffers) {
        context->CopyResource(back.Get(), source);
    } else {
        for (UINT i = 0; i < copyCount; ++i) {
            const RECT &r = copies[i];
            if (r.left < 0 || r.top < 0 || r.right <= r.left || r.bottom <= r.top ||
                (UINT)r.right > width || (UINT)r.bottom > height) return E_INVALIDARG;
            D3D11_BOX box{(UINT)r.left, (UINT)r.top, 0, (UINT)r.right, (UINT)r.bottom, 1};
            context->CopySubresourceRegion(back.Get(), 0, box.left, box.top, 0, source, 0, &box);
        }
    }
    const bool needsReveal = composition && !committed && !dragDetached;
    const bool attachingAfterDrag = dragDetached && !dragging;
    const bool firstChild = child && !childVisible;
    const bool needsWait = needsReveal || attachingAfterDrag || firstChild;
    if (needsWait) {
        idleWait = {};
        copyStatus = S_OK;
        context->End(copyComplete.Get());
        context->Flush();
    }
    if (child && !childVisible) {
        ShowWindow(child, SW_SHOWNOACTIVATE);
        childVisible = true;
    }
    hr = chain->Present1(vsync ? 1 : 0, 0, &parameters);
    if (FAILED(hr) || (composition && hr != S_OK)) return hr;
    if (needsWait) {
        HRESULT copied = waitLive();
        if (FAILED(copied)) return copied;
    }
    if (needsReveal && FAILED(hr = reveal())) return hr;
    // Retry a failed reattachment after the resize resources were released.
    if (attachingAfterDrag && !drag && FAILED(hr = attachDrag())) return hr;
    if (SUCCEEDED(hr)) {
        full = hr == DXGI_STATUS_OCCLUDED;
        frameSlot.presented(slot);
    }
    return hr;
}

HRESULT RunePresentQueue::waitLive() {
    // Present1 accepted the buffer. Keep the last CPU frame visible until the
    // GPU has completed its copy, including on a slow or removed adapter.
    const bool live = idleWait.waitLive([&] {
        const ULONGLONG deadline = GetTickCount64() + 250;
        while ((copyStatus = context->GetData(copyComplete.Get(), nullptr, 0,
                                              D3D11_ASYNC_GETDATA_DONOTFLUSH)) == S_FALSE) {
            if (GetTickCount64() >= deadline) {
                copyStatus = HRESULT_FROM_WIN32(WAIT_TIMEOUT);
                break;
            }
            Sleep(1);
        }
        return copyStatus == S_OK;
    }, [&] {
        Microsoft::WRL::ComPtr<ID3D11Device> device;
        context->GetDevice(&device);
        copyStatus = device ? device->GetDeviceRemovedReason() : DXGI_ERROR_DEVICE_REMOVED;
        return SUCCEEDED(copyStatus);
    });
    return live ? S_OK : FAILED(copyStatus) ? copyStatus : E_FAIL;
}

HRESULT RunePresentQueue::reveal() {
    HRESULT hr = waitLive();
    if (FAILED(hr)) return hr;
    if (FAILED(hr = target->SetRoot(root.Get()))) return hr;
    if (FAILED(hr = composition->Commit())) return hr;
    committed = true;
    return S_OK;
}
#endif
