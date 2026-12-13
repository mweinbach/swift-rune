// Checks that DWM uses the decoder's visual above an opaque child flip-window surrogate.
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <dcomp.h>
#include <dwmapi.h>
#include <wrl/client.h>
#include <cstdio>
#include <thread>
#include "RuneWinVideoLayer.h"
using Microsoft::WRL::ComPtr;

static bool pixel(HWND owner, int x, int y, COLORREF expected) {
    POINT p{x, y};
    ClientToScreen(owner, &p);
    COLORREF last = CLR_INVALID;
    for (unsigned i = 0; i < 120; ++i) {
        MSG msg;
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
        DwmFlush();
        HDC dc = GetDC(nullptr);
        last = GetPixel(dc, p.x, p.y);
        ReleaseDC(nullptr, dc);
        if (last == expected) return true;
        Sleep(6);
    }
    std::printf("DWM pixel (%d,%d) wanted %06lx got %06lx\n", x, y, expected, last);
    return false;
}

// Reuse an existing composition root with an opaque blue UI and a small
// transparent opening. The visual must stay behind all the other UI pixels.
static bool underlay(HWND window, ID3D11Device *device, ID3D11DeviceContext *context,
                     ID3D11Texture2D *green) {
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory2> factory;
    if (FAILED(device->QueryInterface(IID_PPV_ARGS(&dxgi))) || FAILED(dxgi->GetAdapter(&adapter)) ||
        FAILED(adapter->GetParent(IID_PPV_ARGS(&factory)))) return false;
    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = 128; desc.Height = 128; desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1; desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2; desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    desc.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    ComPtr<IDXGISwapChain1> chain;
    ComPtr<ID3D11Texture2D> back;
    if (FAILED(factory->CreateSwapChainForComposition(device, &desc, nullptr, &chain)) ||
        FAILED(chain->GetBuffer(0, IID_PPV_ARGS(&back)))) return false;
    UINT32 pixels[128 * 128];
    for (int y = 0; y < 128; ++y) for (int x = 0; x < 128; ++x)
        pixels[x + 128 * y] = x >= 25 && x < 35 && y >= 25 && y < 35 ? 0 : 0xff0000ffu;
    context->UpdateSubresource(back.Get(), 0, nullptr, pixels, 128 * 4, 0);
    if (FAILED(chain->Present(0, 0))) return false;

    ComPtr<IDCompositionDevice> composition;
    ComPtr<IDCompositionTarget> target;
    ComPtr<IDCompositionVisual> root, ui;
    if (FAILED(DCompositionCreateDevice(dxgi.Get(), IID_PPV_ARGS(&composition))) ||
        FAILED(composition->CreateTargetForHwnd(window, FALSE, &target)) ||
        FAILED(composition->CreateVisual(&root)) || FAILED(composition->CreateVisual(&ui)) ||
        FAILED(ui->SetContent(chain.Get())) || FAILED(root->AddVisual(ui.Get(), TRUE, nullptr)) ||
        FAILED(target->SetRoot(root.Get())) || FAILED(composition->Commit())) return false;
    RuneWinVideoTree tree{composition.Get(), root.Get(), ui.Get()};
    auto *host = rune_win_video_underlay(tree);
    if (!host || !pixel(window, 40, 30, RGB(0, 0, 255))) return false;
    auto *layer = rune_win_video_prepare(host, green, 0, 32, 32, 16, 16, 32, 32, 0, 0, 32, 32, 0, 1);
    if (!layer || !rune_win_video_attach(host, layer) || !pixel(window, 30, 30, RGB(0, 255, 0)) ||
        !pixel(window, 40, 30, RGB(0, 0, 255))) return false;
    rune_win_video_hide(host, layer);
    rune_win_video_window_free(host);
    return pixel(window, 30, 30, RGB(0, 0, 0)) && pixel(window, 40, 30, RGB(0, 0, 255));
}

int main() {
    SetProcessDPIAware();
    HINSTANCE inst = GetModuleHandleW(nullptr);
    WNDCLASSW klass{};
    klass.lpfnWndProc = DefWindowProcW;
    klass.hInstance = inst;
    klass.lpszClassName = L"RuneVideoPlaneProbe";
    klass.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    RegisterClassW(&klass);
    HWND window = CreateWindowExW(WS_EX_TOPMOST | WS_EX_NOACTIVATE, klass.lpszClassName, L"Rune video plane",
                                  WS_POPUP, 100, 120, 128, 128, nullptr, nullptr, inst, nullptr);
    HWND child = CreateWindowExW(0, klass.lpszClassName, L"", WS_CHILD | WS_VISIBLE,
                                  0, 0, 128, 128, window, nullptr, inst, nullptr);
    if (!window || !child) return 1;
    ShowWindow(window, SW_SHOWNOACTIVATE);
    UpdateWindow(window); UpdateWindow(child);
    if (!pixel(window, 30, 30, RGB(0, 0, 0))) return 2;

    ComPtr<ID3D11Device> dev;
    ComPtr<ID3D11DeviceContext> context;
    HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
                                  nullptr, 0, D3D11_SDK_VERSION, &dev, nullptr, &context);
    if (FAILED(hr)) hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                          nullptr, 0, D3D11_SDK_VERSION, &dev, nullptr, &context);
    if (FAILED(hr)) return 3;
    RuneWinVideoWindow *host = rune_win_video_window(window);
    if (!host) return 4;
    UINT32 pixels[32 * 32];
    for (auto &p : pixels) p = 0xffff0000u;
    D3D11_TEXTURE2D_DESC d{};
    d.Width = 32; d.Height = 32; d.MipLevels = 1; d.ArraySize = 1;
    d.Format = DXGI_FORMAT_B8G8R8A8_UNORM; d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    D3D11_SUBRESOURCE_DATA data{pixels, 128, 0};
    ComPtr<ID3D11Texture2D> tex;
    if (FAILED(dev->CreateTexture2D(&d, &data, &tex))) return 5;
    RuneWinVideoLayer *layer = nullptr;
    std::thread([&] {
        layer = rune_win_video_prepare(host, tex.Get(), 0, 32, 32, 16, 16, 32, 32, 7, 0, 26, 32, 0, 1);
    }).join();
    if (!layer || !pixel(window, 30, 30, RGB(0,0,0)) || !rune_win_video_attach(host, layer) || !pixel(window, 30, 30, RGB(255, 0, 0)) || !pixel(window, 20, 30, RGB(0, 0, 0)) || !pixel(window, 44, 30, RGB(0, 0, 0))) return 6;
    for (auto &p : pixels) p = 0xff00ff00u;
    int presented = 0;
    std::thread([&] {
        context->UpdateSubresource(tex.Get(), 0, nullptr, pixels, 128, 0);
        presented = rune_win_video_present(layer, tex.Get(), 0);
    }).join();
    if (!presented || !pixel(window, 30, 30, RGB(0, 255, 0))) return 7;
    rune_win_video_hide(host, layer);
    if (!pixel(window, 30, 30, RGB(0, 0, 0))) return 8;
    std::printf("PASS DComp two independently presented colors above child, clipped extent, and demotion\n");

    d.Format = DXGI_FORMAT_NV12;
    d.BindFlags = D3D11_BIND_DECODER;
    ComPtr<ID3D11Texture2D> nv12;
    BYTE yuv[32 * 32 * 3 / 2];
    for (int i = 0; i < 32 * 32; ++i) yuv[i] = 235;
    for (size_t i = 32 * 32; i < sizeof(yuv); ++i) yuv[i] = 128;
    D3D11_SUBRESOURCE_DATA planes{yuv, 32, 0};
    hr = dev->CreateTexture2D(&d, &planes, &nv12);
    auto *yuvLayer = SUCCEEDED(hr) ? rune_win_video_prepare(host, nv12.Get(), 0, 32, 32, 16, 16, 47, 57, 0, 0, 47, 57, 0, 1) : nullptr;
    if (yuvLayer) {
        if (!rune_win_video_attach(host, yuvLayer) || !pixel(window, 29, 30, RGB(255,255,255)) || !pixel(window, 64, 30, RGB(0,0,0))) return 9;
        rune_win_video_hide(host, yuvLayer);
        std::printf("PASS NV12 limited white to odd-sized 47x57 visual\n");
        // The interchange ring is shader-readable; some adapters require the
        // processor to use its own decoder-bindable copy of this texture.
        nv12.Reset();
        d.Width = 64; d.Height = 36;
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        BYTE ring[64 * 36 * 3 / 2];
        for (size_t i = 0; i < sizeof(ring); ++i) ring[i] = i < 64 * 36 ? 235 : 128;
        D3D11_SUBRESOURCE_DATA picture{ring, 64, 0};
        if (SUCCEEDED(dev->CreateTexture2D(&d, &picture, &nv12))) {
            yuvLayer = rune_win_video_prepare(host, nv12.Get(), 0, 64, 36, 0, 0, 128, 72, 0, 0, 128, 72, 0, 1);
            if (!yuvLayer || !pixel(window, 29, 30, RGB(0,0,0)) || !rune_win_video_attach(host, yuvLayer) ||
                !pixel(window, 29, 30, RGB(255,255,255))) return 11;
            rune_win_video_hide(host, yuvLayer);
            std::printf("PASS shader-readable decoder-ring texture on video visual\n");
        }
    } else {
        if (!pixel(window, 29, 30, RGB(0,0,0))) return 10;
        std::printf("NV12 video processor unavailable (texture HRESULT %08lx), UI pixel preserved\n", hr);
    }
    rune_win_video_window_free(host);
    DestroyWindow(child);
    InvalidateRect(window, nullptr, TRUE);
    UpdateWindow(window);
    if (!underlay(window, dev.Get(), context.Get(), tex.Get())) return 12;
    std::printf("PASS DirectComposition underlay, UI overlay, and after-demotion UI ownership\n");
    DestroyWindow(window);
    return 0;
}
