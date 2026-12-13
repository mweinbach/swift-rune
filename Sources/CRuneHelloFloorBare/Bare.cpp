// Win32 and Direct3D baseline for examples/hello-floor. Load the requested API
// on demand so the GDI measurement doesn't include a graphics runtime.
#include "CRuneHelloFloorBare.h"
#include <stdio.h>

#ifndef _WIN32
int rune_hello_floor_bare(const char *, const char *) {
    fputs("hello-floor-bare measures Direct3D: Windows only\n", stderr);
    return 0;
}
#else

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0a00
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <dwmapi.h>
#include <d3d11.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <wrl/client.h>
#include <string.h>

namespace {
using Microsoft::WRL::ComPtr;
constexpr wchar_t className[] = L"hello-floor-bare";
constexpr float gray = 0x1e / 255.f;
constexpr float bg[] = {gray, gray, gray, 1.f};

enum class Step { device, queue, swapchain, frame };

Step parseStep(const char *step) {
    if (!strcmp(step, "device")) return Step::device;
    if (!strcmp(step, "queue")) return Step::queue;
    if (!strcmp(step, "swapchain")) return Step::swapchain;
    return Step::frame;
}

struct Library {
    HMODULE handle = nullptr;
    template<class T> T resolve(const wchar_t *dll, const char *name) {
        handle = LoadLibraryExW(dll, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return handle ? reinterpret_cast<T>(GetProcAddress(handle, name)) : nullptr;
    }
    ~Library() { if (handle) FreeLibrary(handle); }
};

#define CHECK(call) do { \
    const HRESULT hr_ = (call); \
    if (FAILED(hr_)) { \
        fprintf(stderr, "hello-floor-bare: %s failed (0x%08lx)\n", #call, (unsigned long)hr_); \
        return hr_; \
    } \
} while (0)

HRESULT selectAdapter(IDXGIFactory2 *factory, ComPtr<IDXGIAdapter1> &adapter) {
    // A substring longer than the DXGI name can't match. Keep UTF-16 for non-ASCII names.
    wchar_t name[129]{};
    DWORD length = GetEnvironmentVariableW(L"HELLO_FLOOR_ADAPTER", name, ARRAYSIZE(name));
    for (UINT index = 0; length < ARRAYSIZE(name); ++index) {
        HRESULT hr = factory->EnumAdapters1(index, adapter.ReleaseAndGetAddressOf());
        if (hr == DXGI_ERROR_NOT_FOUND) break;
        if (FAILED(hr) || !length) return hr;
        DXGI_ADAPTER_DESC1 desc{};
        if (SUCCEEDED(adapter->GetDesc1(&desc)) &&
            FindNLSStringEx(LOCALE_NAME_INVARIANT, FIND_FROMSTART | NORM_IGNORECASE,
                            desc.Description, -1, name, -1, nullptr, nullptr, nullptr, 0) >= 0)
            return S_OK;
    }
    fputs("hello-floor-bare: no adapter with that name\n", stderr);
    return DXGI_ERROR_NOT_FOUND;
}

// Owned by the window thread. Release COM objects before unloading their DLLs.
struct Gpu {
    Library dxgi, d3d;
    ComPtr<ID3D11Device> device11;
    ComPtr<ID3D11DeviceContext> context;
    ComPtr<ID3D12Device> device12;
    ComPtr<ID3D12CommandQueue> queue;
    ComPtr<IDXGISwapChain1> swap11;
    ComPtr<IDXGISwapChain3> swap12;
    ComPtr<ID3D12DescriptorHeap> heap;
    ComPtr<ID3D12CommandAllocator> allocator;
    ComPtr<ID3D12GraphicsCommandList> list;
    ComPtr<ID3D12Fence> fence;
    UINT64 submitted = 0;
    bool draws = false;

    HRESULT start(HWND window, UINT width, UINT height, const char *api, Step step) {
        const bool use11 = !strcmp(api, "d3d11");
        if (!use11 && strcmp(api, "d3d12")) return S_OK;

        auto makeFactory = dxgi.resolve<decltype(&CreateDXGIFactory2)>(L"dxgi.dll", "CreateDXGIFactory2");
        if (!makeFactory) return HRESULT_FROM_WIN32(GetLastError());
        ComPtr<IDXGIFactory2> factory;
        CHECK(makeFactory(0, IID_PPV_ARGS(&factory)));
        ComPtr<IDXGIAdapter1> adapter;
        CHECK(selectAdapter(factory.Get(), adapter));

        DXGI_SWAP_CHAIN_DESC1 desc{};
        desc.Width = width;
        desc.Height = height;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        desc.BufferCount = 2;
        desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;

        if (use11) {
            auto create = d3d.resolve<decltype(&D3D11CreateDevice)>(L"d3d11.dll", "D3D11CreateDevice");
            if (!create) return HRESULT_FROM_WIN32(GetLastError());
            CHECK(create(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                         nullptr, 0, D3D11_SDK_VERSION, &device11, nullptr, &context));
            if (step <= Step::queue) return S_OK;
            CHECK(factory->CreateSwapChainForHwnd(device11.Get(), window, &desc, nullptr, nullptr, &swap11));
        } else {
            auto create = d3d.resolve<decltype(&D3D12CreateDevice)>(L"d3d12.dll", "D3D12CreateDevice");
            if (!create) return HRESULT_FROM_WIN32(GetLastError());
            CHECK(create(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&device12)));
            if (step == Step::device) return S_OK;
            D3D12_COMMAND_QUEUE_DESC commands{};
            commands.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
            CHECK(device12->CreateCommandQueue(&commands, IID_PPV_ARGS(&queue)));
            if (step == Step::queue) return S_OK;
            ComPtr<IDXGISwapChain1> swap;
            CHECK(factory->CreateSwapChainForHwnd(queue.Get(), window, &desc, nullptr, nullptr, &swap));
            CHECK(swap.As(&swap12));
            if (step == Step::swapchain) return S_OK;

            D3D12_DESCRIPTOR_HEAP_DESC views{};
            views.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
            views.NumDescriptors = 1;
            CHECK(device12->CreateDescriptorHeap(&views, IID_PPV_ARGS(&heap)));
            CHECK(device12->CreateCommandAllocator(commands.Type, IID_PPV_ARGS(&allocator)));
            CHECK(device12->CreateCommandList(0, commands.Type, allocator.Get(), nullptr, IID_PPV_ARGS(&list)));
            CHECK(list->Close());
            CHECK(device12->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence)));
        }
        draws = step == Step::frame;
        return S_OK;
    }

    HRESULT wait() {
        if (!submitted || fence->GetCompletedValue() >= submitted) return S_OK;
        HANDLE done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!done) return HRESULT_FROM_WIN32(GetLastError());
        HRESULT hr = fence->SetEventOnCompletion(submitted, done);
        if (SUCCEEDED(hr) && WaitForSingleObject(done, INFINITE) != WAIT_OBJECT_0)
            hr = HRESULT_FROM_WIN32(GetLastError());
        CloseHandle(done);
        return hr;
    }

    HRESULT draw(UINT width = 0, UINT height = 0) {
        if (!draws) return S_OK;
        if (swap11) {
            if (width && height) {
                context->ClearState();
                CHECK(swap11->ResizeBuffers(0, width, height, DXGI_FORMAT_UNKNOWN, 0));
            }
            ComPtr<ID3D11Texture2D> back;
            ComPtr<ID3D11RenderTargetView> view;
            CHECK(swap11->GetBuffer(0, IID_PPV_ARGS(&back)));
            CHECK(device11->CreateRenderTargetView(back.Get(), nullptr, &view));
            context->ClearRenderTargetView(view.Get(), bg);
            return swap11->Present(0, 0);
        }

        // The allocator, render-target descriptor and buffers belong to the last
        // submission until the queue reaches its fence.
        CHECK(wait());
        if (width && height) CHECK(swap12->ResizeBuffers(0, width, height, DXGI_FORMAT_UNKNOWN, 0));
        ComPtr<ID3D12Resource> back;
        CHECK(swap12->GetBuffer(swap12->GetCurrentBackBufferIndex(), IID_PPV_ARGS(&back)));
        auto view = heap->GetCPUDescriptorHandleForHeapStart();
        device12->CreateRenderTargetView(back.Get(), nullptr, view);
        CHECK(allocator->Reset());
        CHECK(list->Reset(allocator.Get(), nullptr));
        D3D12_RESOURCE_BARRIER barrier{};
        barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        barrier.Transition.pResource = back.Get();
        barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
        barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
        list->ResourceBarrier(1, &barrier);
        list->ClearRenderTargetView(view, bg, 0, nullptr);
        barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
        barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
        list->ResourceBarrier(1, &barrier);
        CHECK(list->Close());
        ID3D12CommandList *lists[] = {list.Get()};
        queue->ExecuteCommandLists(1, lists);
        HRESULT presented = swap12->Present(0, 0);
        CHECK(queue->Signal(fence.Get(), submitted + 1));
        ++submitted;
        return presented;
    }
};

LRESULT CALLBACK windowProc(HWND window, UINT message, WPARAM wp, LPARAM lp) {
    auto *gpu = reinterpret_cast<Gpu *>(GetWindowLongPtrW(window, GWLP_USERDATA));
    switch (message) {
    case WM_PAINT: {
        PAINTSTRUCT ps{};
        HDC dc = BeginPaint(window, &ps);
        if (!gpu || !gpu->draws) {
            auto brush = reinterpret_cast<HBRUSH>(GetClassLongPtrW(window, GCLP_HBRBACKGROUND));
            FillRect(dc, &ps.rcPaint, brush);
        }
        EndPaint(window, &ps);
        return 0;
    }
    case WM_SIZE:
        if (gpu && LOWORD(lp) && HIWORD(lp) && FAILED(gpu->draw(LOWORD(lp), HIWORD(lp))))
            PostQuitMessage(1);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    default:
        return DefWindowProcW(window, message, wp, lp);
    }
}

int show(HWND window, UINT width, UINT height, const char *api, Step step) {
    Gpu gpu;
    HRESULT hr = gpu.start(window, width, height, api, step);
    if (SUCCEEDED(hr)) hr = gpu.draw();
    int result = 1;
    if (SUCCEEDED(hr)) {
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(&gpu));
        ShowWindow(window, SW_SHOWNOACTIVATE);
        MSG msg{};
        BOOL status;
        while ((status = GetMessageW(&msg, nullptr, 0, 0)) > 0) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (!status) result = static_cast<int>(msg.wParam);
    } else {
        fprintf(stderr, "hello-floor-bare: %s startup failed (0x%08lx)\n", api, (unsigned long)hr);
    }
    if (IsWindow(window)) DestroyWindow(window);
    return FAILED(gpu.wait()) ? 1 : result;
}
} // namespace

int rune_hello_floor_bare(const char *api, const char *step) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    WNDCLASSW wc{};
    wc.lpfnWndProc = windowProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = className;
    wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    wc.hbrBackground = CreateSolidBrush(RGB(0x1e, 0x1e, 0x1e));
    if (!RegisterClassW(&wc)) {
        DeleteObject(wc.hbrBackground);
        return 1;
    }

    const UINT dpi = GetDpiForSystem();
    const int width = 480 * dpi / 96, height = 320 * dpi / 96;
    RECT rect{0, 0, width, height};
    AdjustWindowRectExForDpi(&rect, WS_OVERLAPPEDWINDOW, FALSE, 0, dpi);
    HWND window = CreateWindowExW(0, className, L"Hello floor (bare)", WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, rect.right - rect.left, rect.bottom - rect.top,
        nullptr, nullptr, wc.hInstance, nullptr);
    int result = 1;
    if (window) {
        const BOOL dark = TRUE;
        // DWMWA_USE_IMMERSIVE_DARK_MODE also works with older SDK headers.
        DwmSetWindowAttribute(window, 20, &dark, sizeof(dark));
        result = show(window, width, height, api ? api : "win32", parseStep(step ? step : "frame"));
    }
    UnregisterClassW(className, wc.hInstance);
    return result;
}
#endif
