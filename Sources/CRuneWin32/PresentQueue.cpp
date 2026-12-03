#ifdef _WIN32
#include "PresentQueue.hpp"
#include <climits>

namespace {
constexpr UINT swapFlags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
volatile LONG nextToken = 0;
// `window/win32/slot.rs` (b2b3ced72): one registered wait lasts `waitMs` before waking the loop
// to re-check liveness; a timeout alone never grants a draw. After `initialProbeTimeouts`
// consecutive timeouts (5 s), doubling after every unconfirmed probe, one fallback draw is granted.
constexpr LONGLONG waitMs = 100;
constexpr UINT initialProbeTimeouts = 50;
constexpr int maxDrain = 64;
constexpr LONG waitPending = 0, waitSignalled = 1, waitTimedOut = 2;
constexpr int slotStale = 0, slotReady = 1, slotTimedOut = 2, slotProbe = 3;

UINT timeoutBudget(UINT probes) {
    if (probes >= 32) return UINT_MAX;
    unsigned long long budget = static_cast<unsigned long long>(initialProbeTimeouts) << probes;
    return budget > UINT_MAX ? UINT_MAX : static_cast<UINT>(budget);
}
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
    static const auto create = [] {
        HMODULE library = LoadLibraryExW(L"dcomp.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return library ? reinterpret_cast<decltype(&DCompositionCreateDevice)>(
            GetProcAddress(library, "DCompositionCreateDevice")) : nullptr;
    }();
    if (!create) return E_NOINTERFACE;
    HRESULT hr = create(dxgi, IID_PPV_ARGS(&composition));
    if (FAILED(hr)) return hr;
    topmost = compositionTopmost;
    // The upper target belongs to promoted video or caller-requested compositionTopmost (#2970).
    // The lower target covers the GDI redirection surface in one transaction once ready.
    if (FAILED(hr = composition->CreateTargetForHwnd(owner, compositionTopmost ? TRUE : FALSE, &target))) return hr;
    if (FAILED(hr = composition->CreateVisual(&visual))) return hr;
    if (FAILED(hr = visual->SetContent(surface))) return hr;
    if (FAILED(hr = target->SetRoot(visual.Get()))) return hr;
    D3D11_QUERY_DESC completed{D3D11_QUERY_EVENT, 0};
    return device->CreateQuery(&completed, &firstCopy);
}

HRESULT RunePresentQueue::open(HWND window, UINT wakeMessage, ID3D11Device *device, UINT w, UINT h, bool overGdi, bool compositionTopmost) {
    using Microsoft::WRL::ComPtr;
    if (w == 0 || h == 0) return E_INVALIDARG;
    owner = window;
    wake = wakeMessage;
    token = static_cast<ULONG_PTR>(InterlockedIncrement(&nextToken));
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
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    desc.Flags = swapFlags;
    ComPtr<IDXGISwapChain1> base;
    if (overGdi) {
        if (FAILED(hr = factory->CreateSwapChainForComposition(device, &desc, nullptr, &base))) return hr;
        if (FAILED(hr = openComposition(device, dxgi.Get(), base.Get(), compositionTopmost))) return hr;
    } else {
        child = makeChild(owner, w, h);
        if (!child) return HRESULT_FROM_WIN32(GetLastError());
        if (FAILED(hr = factory->CreateSwapChainForHwnd(device, child, &desc, nullptr, nullptr, &base))) return hr;
        factory->MakeWindowAssociation(owner, DXGI_MWA_NO_ALT_ENTER);
    }
    if (FAILED(hr = base.As(&chain))) return hr;
    if (FAILED(hr = chain->SetMaximumFrameLatency(1))) return hr;
    slot = chain->GetFrameLatencyWaitableObject();
    if (!slot) return E_HANDLE;
    wait = CreateThreadpoolWait(notify, this, nullptr);
    if (!wait) return HRESULT_FROM_WIN32(GetLastError());
    childVisible = false;
    device->GetImmediateContext(&context);
    width = w;
    height = h;
    return S_OK;
}

void RunePresentQueue::cancelWait() {
    if (!wait) return;
    SetThreadpoolWait(wait, nullptr, nullptr);
    WaitForThreadpoolWaitCallbacks(wait, TRUE);
    waiting = false;
}

RunePresentQueue::~RunePresentQueue() {
    cancelWait();
    if (wait) {
        CloseThreadpoolWait(wait);
        wait = nullptr;
    }
    if (child) ShowWindow(child, SW_HIDE);
    if (slot) CloseHandle(slot);
    // Tear down DXGI swap-chain surfaces before detaching DirectComposition visual/target
    // and committing on drop (#2957).
    firstCopy.Reset();
    context.Reset();
    chain.Reset();
    if (visual) {
        (void)visual->SetContent(nullptr);
        (void)visual->RemoveAllVisuals();
    }
    if (target) {
        (void)target->SetRoot(nullptr);
    }
    if (composition) {
        (void)composition->Commit();
    }
    committed = false;
    visual.Reset();
    target.Reset();
    composition.Reset();
    if (child && IsWindow(child)) DestroyWindow(child);
}

void RunePresentQueue::hide() {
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
    cancelWait();
    token = static_cast<ULONG_PTR>(InterlockedIncrement(&nextToken));
    HRESULT hr = chain->ResizeBuffers(0, w, h, DXGI_FORMAT_UNKNOWN, swapFlags);
    if (FAILED(hr)) return hr;
    if (child && !SetWindowPos(child, nullptr, 0, 0, w, h, SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER))
        return HRESULT_FROM_WIN32(GetLastError());
    width = w;
    height = h;
    owed = false;
    clearSlot();
    full = true;
    return S_OK;
}

void RunePresentQueue::clearSlot() {
    probing = false;
    timeouts = 0;
    probes = 0;
}

VOID CALLBACK RunePresentQueue::notify(PTP_CALLBACK_INSTANCE, PVOID arg, PTP_WAIT, TP_WAIT_RESULT result) {
    auto queue = static_cast<RunePresentQueue *>(arg);
    // Record whether the swap chain signalled or the liveness wait only timed out, so `awakened`
    // keeps backpressure on a timeout instead of marking the slot free (b2b3ced72).
    InterlockedExchange(&queue->outcome, result == WAIT_TIMEOUT ? waitTimedOut : waitSignalled);
    PostMessageW(queue->owner, queue->wake, queue->token, 0);
}

bool RunePresentQueue::take() {
    // Waiting: the registered wait asks for this frame.
    if (waiting) return false;
    // Free, or a granted probe: draw now.
    if (!owed) return true;
    switch (WaitForSingleObject(slot, 0)) {
    case WAIT_OBJECT_0:
        // A frame drawn without taking the count (after a reset, or a fallback probe) leaves a
        // surplus count: drain it so later frames keep waiting for the compositor. Bounded in
        // case the handle is not a semaphore.
        for (int i = 0; i < maxDrain; ++i) {
            if (WaitForSingleObject(slot, 0) != WAIT_OBJECT_0) break;
        }
        owed = false;
        clearSlot();
        return true;
    case WAIT_TIMEOUT:
        if (wait) {
            LARGE_INTEGER due{};
            due.QuadPart = -waitMs * 10000LL;
            FILETIME ft{ static_cast<DWORD>(due.LowPart), static_cast<DWORD>(due.HighPart) };
            // A fresh token per registration lets `awakened` ignore wakes from replaced waits.
            token = static_cast<ULONG_PTR>(InterlockedIncrement(&nextToken));
            InterlockedExchange(&outcome, waitPending);
            waiting = true;
            SetThreadpoolWait(wait, slot, &ft);
            return false;
        }
        // No thread-pool wait: draw, and let presentation find what it finds.
        owed = false;
        clearSlot();
        return true;
    default:
        // WAIT_FAILED / WAIT_ABANDONED: the handle is no longer valid; don't loop on it.
        owed = false;
        clearSlot();
        return true;
    }
}

int RunePresentQueue::awakened(ULONG_PTR messageToken) {
    if (!waiting || messageToken != token) return slotStale;
    const LONG seen = InterlockedCompareExchange(&outcome, waitPending, waitPending);
    if (seen == waitPending) return slotStale;
    waiting = false;
    if (seen == waitTimedOut) {
        // Still full: stay owed so the next frame re-checks liveness and re-arms the wait, and
        // only grant an unconfirmed probe draw once the backed-off budget has expired.
        const UINT next = timeouts == UINT_MAX ? timeouts : timeouts + 1;
        if (next >= timeoutBudget(probes)) {
            owed = false;
            probing = true;
            timeouts = 0;
            if (probes != UINT_MAX) ++probes;
            return slotProbe;
        }
        timeouts = next;
        return slotTimedOut;
    }
    owed = false;
    clearSlot();
    return slotReady;
}

HRESULT RunePresentQueue::present(ID3D11Texture2D *source, const RECT *dirty, UINT count) {
    Microsoft::WRL::ComPtr<ID3D11Texture2D> back;
    HRESULT hr = chain->GetBuffer(0, IID_PPV_ARGS(&back));
    if (FAILED(hr)) return hr;
    DXGI_PRESENT_PARAMETERS parameters{};
    if (full || !count) {
        context->CopyResource(back.Get(), source);
    } else {
        for (UINT i = 0; i < count; ++i) {
            const RECT &r = dirty[i];
            if (r.left < 0 || r.top < 0 || r.right <= r.left || r.bottom <= r.top ||
                (UINT)r.right > width || (UINT)r.bottom > height) return E_INVALIDARG;
            D3D11_BOX box{(UINT)r.left, (UINT)r.top, 0, (UINT)r.right, (UINT)r.bottom, 1};
            context->CopySubresourceRegion(back.Get(), 0, box.left, box.top, 0, source, 0, &box);
        }
        parameters.DirtyRectsCount = count;
        parameters.pDirtyRects = const_cast<RECT *>(dirty);
    }
    if (firstCopy) {
        context->End(firstCopy.Get());
        context->Flush();
    }
    if (child && !childVisible) {
        ShowWindow(child, SW_SHOWNOACTIVATE);
        childVisible = true;
    }
    hr = chain->Present1(1, 0, &parameters);
    if (composition && hr != S_OK) return hr;
    if (firstCopy && FAILED(hr = reveal())) return hr;
    if (SUCCEEDED(hr)) {
        full = hr == DXGI_STATUS_OCCLUDED;
        owed = true;
        // A presented probe keeps its consecutive count so the next budget doubles; any
        // confirmed draw resets it (`Slot::presented`).
        if (!probing) probes = 0;
        probing = false;
        timeouts = 0;
    }
    return hr;
}

HRESULT RunePresentQueue::reveal() {
    // Present1 accepted the buffer. Keep the last CPU frame visible until the
    // GPU has completed its copy, including on a slow or removed adapter.
    ULONGLONG deadline = GetTickCount64() + 250;
    HRESULT hr;
    while ((hr = context->GetData(firstCopy.Get(), nullptr, 0, D3D11_ASYNC_GETDATA_DONOTFLUSH)) == S_FALSE) {
        if (GetTickCount64() >= deadline) return HRESULT_FROM_WIN32(WAIT_TIMEOUT);
        Sleep(1);
    }
    if (FAILED(hr)) return hr;
    if (FAILED(hr = composition->Commit())) return hr;
    committed = true;
    firstCopy.Reset();
    return S_OK;
}
#endif
