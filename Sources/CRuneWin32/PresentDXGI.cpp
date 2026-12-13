#ifdef _WIN32
#include "PresentQueue.hpp"
#include "PresentDXGI.h"
#include "PresentGuard.h"
#include "HandoverPolicy.h"
#include "DXGIFactory.hpp"
#include "PresentInterop.h"
#include "include/RuneSharedTexture.h"
#include <cstdio>
#include "SystemLibrary.hpp"
#include <new>

using Microsoft::WRL::ComPtr;

struct RuneDXGIPresenter {
    HWND window;
    UINT width, height;
    bool overGdi, hardware, composition, vrrGuard;
    RuneDXGIWholeFrames whole;
    RunePresentQueue queue;
    RunePresentInterop *interop;
};

void rune_dxgi_report(const char *path, const char *detail, HRESULT result) {
    wchar_t enabled[2];
    if (GetEnvironmentVariableW(L"RUNE_GPU_INFO", enabled, 2) == 1 && enabled[0] == L'1') {
        std::fprintf(stderr, "[rune.gpu] windows_present=%s reason=%s hr=0x%08lx\n", path, detail,
                     static_cast<unsigned long>(result));
    }
}

namespace {
template<typename T> T entry(const wchar_t *dll, const char *name) {
    HMODULE lib = RuneSystemLibrary::load(dll);
    return lib ? reinterpret_cast<T>(GetProcAddress(lib, name)) : nullptr;
}
HRESULT createDevice(ComPtr<ID3D11Device> &device, bool &hardware, bool &nvidia, RuneDXGIWholeFrames &whole) {
    // The frame is rendered by WGL. Open a D3D device on its adapter, including on hybrid laptops.
    static auto deviceFn = entry<decltype(&D3D11CreateDevice)>(L"d3d11.dll", "D3D11CreateDevice");
    if (!deviceFn) return E_NOINTERFACE;
    int32_t high;
    uint32_t low;
    if (!rune_win_shared_adapter(&high, &low)) return DXGI_ERROR_NOT_FOUND;
    ComPtr<IDXGIFactory1> factory;
    HRESULT hr = RuneDXGIFactory::current(factory);
    if (FAILED(hr)) return hr;
    for (UINT i = 0;; ++i) {
        ComPtr<IDXGIAdapter1> adapter;
        if (FAILED(hr = factory->EnumAdapters1(i, &adapter))) return hr;
        DXGI_ADAPTER_DESC1 desc{};
        if (FAILED(adapter->GetDesc1(&desc)) || desc.AdapterLuid.LowPart != low || desc.AdapterLuid.HighPart != high)
            continue;
        hardware = (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) == 0;
        nvidia = hardware && desc.VendorId == 0x10de;
        LARGE_INTEGER version{};
        if (desc.VendorId == 0x8086 &&
            FAILED(adapter->CheckInterfaceSupport(__uuidof(IDXGIDevice), &version))) version.QuadPart = 0;
        whole = rune_dxgi_guard(desc.VendorId, desc.DeviceId, HIWORD(version.HighPart), !hardware);
        return deviceFn(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                        D3D11_SDK_VERSION, &device, nullptr, nullptr);
    }
}
}

static RuneDXGIPresenter *openPresenter(HWND hwnd, UINT wake, bool overGdi,
                                          bool composition, bool transparent, bool topmost = false,
                                          bool allowVRR = true, bool directWarp = false) {
    if (!rune_win_shared_gl_available()) {
        rune_dxgi_report("WGL", "WGL_NV_DX_interop2 unavailable", E_NOINTERFACE);
        return nullptr;
    }
    RECT client{};
    if (!GetClientRect(hwnd, &client) || client.right <= 0 || client.bottom <= 0) return nullptr;
    auto out = new (std::nothrow) RuneDXGIPresenter{};
    if (!out) return nullptr;
    out->window = hwnd;
    out->overGdi = overGdi;
    out->width = static_cast<UINT>(client.right);
    out->height = static_cast<UINT>(client.bottom);
    rune_win_shared_note_window();
    ComPtr<ID3D11Device> device;
    bool nvidia = false;
    HRESULT hr = createDevice(device, out->hardware, nvidia, out->whole);
    // A child HWND can be revealed over the GDI frame on its first successful
    // flip. A transparent client must retain its alpha-capable visual.
    wchar_t overrideKind[32]{};
    const DWORD length = GetEnvironmentVariableW(L"WGPU_DX12_PRESENTATION_SYSTEM", overrideKind, 32);
    RuneHandoverOverride requested = RUNE_HANDOVER_DEFAULT;
    if (length && length < 32) {
        if (!_wcsicmp(overrideKind, L"visual")) requested = RUNE_HANDOVER_VISUAL;
        else if (!_wcsicmp(overrideKind, L"hwnd")) requested = RUNE_HANDOVER_HWND;
    }
    SetLastError(ERROR_SUCCESS);
    const bool pinned = GetEnvironmentVariableW(L"WGPU_ADAPTER_NAME", nullptr, 0) != 0 ||
                        GetLastError() != ERROR_ENVVAR_NOT_FOUND;
    if (rune_handover_prefers_hwnd(overGdi, transparent, pinned, requested, directWarp,
                                   out->whole == RUNE_DXGI_WARP)) composition = false;
    else if (requested == RUNE_HANDOVER_VISUAL || transparent) composition = true;
    out->composition = composition || transparent;
    // Windowed G-SYNC can follow isolated UI presents. Prefer premultiplied
    // composition from the first frame on NVIDIA, falling back if unsupported.
    out->vrrGuard = composition && nvidia && allowVRR;
    bool openingQueue = false;
    const char *stage = "matching D3D11 adapter";
    if (SUCCEEDED(hr)) {
        stage = "WGL/D3D11 shared render target";
        out->interop = rune_present_interop_create(device.Get());
        if (!out->interop || !rune_present_interop_resize(out->interop, client.right, client.bottom)) hr = E_FAIL;
    }
    if (SUCCEEDED(hr)) {
        stage = out->composition ? "uncommitted DirectComposition swap chain" : "waitable flip-sequential swap chain";
        openingQueue = true;
        hr = out->queue.open(hwnd, wake, device.Get(), out->width, out->height,
                             composition, topmost, transparent || out->vrrGuard);
    }
    if (FAILED(hr)) {
        rune_dxgi_report("WGL", stage, hr);
        const bool retry = out->vrrGuard && !transparent;
        rune_dxgi_close(out, true);
        if (retry) return openPresenter(hwnd, wake, overGdi, composition, false, topmost, false);
        // Drop the failed visual and all interop registrations before
        // creating the HWND chain. Do not retry device or GL failures.
        if (openingQueue && composition &&
            rune_handover_can_retry_hwnd(overGdi, transparent, pinned, requested))
            return openPresenter(hwnd, wake, overGdi, false, false, false, false);
        return nullptr;
    }
    rune_dxgi_report("DXGI", "D3D11 flip sequential, latency 1, WGL_NV_DX_interop2", S_OK);
    if (const char *reason = rune_dxgi_whole_frames_reason(out)) rune_dxgi_report("whole_frames", reason, S_OK);
    return out;
}

const char *rune_dxgi_whole_frames_reason(const RuneDXGIPresenter *p) {
    if (!p) return nullptr;
    switch (p->whole) {
        case RUNE_DXGI_WARP: return "dx12 warp";
        case RUNE_DXGI_LEGACY_INTEL: return "legacy intel dx12";
        default: return nullptr;
    }
}

RuneDXGIPresenter *rune_dxgi_open(HWND hwnd, UINT wake) {
    return openPresenter(hwnd, wake, false, false, false);
}

RuneDXGIPresenter *rune_dxgi_open_warp_handover(HWND hwnd, UINT wake) {
    return openPresenter(hwnd, wake, true, true, false, false, true, true);
}

RuneDXGIPresenter *rune_dxgi_open_visual(HWND hwnd, UINT wake, int cpuFirst, int transparent, int topmost) {
    return openPresenter(hwnd, wake, cpuFirst != 0, true, transparent != 0, topmost != 0);
}

int rune_dxgi_hardware_visual(const RuneDXGIPresenter *p) {
    return p && p->hardware && p->composition;
}

HRESULT rune_dxgi_set_topmost(RuneDXGIPresenter *p, int enabled) {
    return rune_dxgi_hardware_visual(p) ? p->queue.setTopmost(enabled != 0) : E_NOINTERFACE;
}

int rune_dxgi_resize_sync(RuneDXGIPresenter *p, RuneWinResizeCommand command) {
    if (!rune_dxgi_hardware_visual(p)) return 0;
    switch (command) {
    case RUNE_WIN_SYNC_ELIGIBLE: return p->queue.canDrag();
    case RUNE_WIN_SYNC_BEGIN: {
        RECT client{};
        if (!GetClientRect(p->window, &client) || client.right <= 0 || client.bottom <= 0) return 0;
        HRESULT hr = p->queue.beginDrag(client.right, client.bottom);
        if (FAILED(hr)) rune_dxgi_report("DXGI", "synchronized resize unavailable", hr);
        return SUCCEEDED(hr);
    }
    case RUNE_WIN_SYNC_ACTIVE: return p->queue.dragActive();
    case RUNE_WIN_SYNC_DETACH: return SUCCEEDED(p->queue.detachDrag());
    case RUNE_WIN_SYNC_EXIT: p->queue.endDrag(); return 1;
    case RUNE_WIN_SYNC_ATTACH: return SUCCEEDED(p->queue.attachDrag());
    case RUNE_WIN_SYNC_RELEASE: p->queue.releaseDrag(); return 1;
    default: return 0;
    }
}

static HRESULT abandonDrag(RuneDXGIPresenter *p, HRESULT cause, UINT width, UINT height) {
    rune_dxgi_report("DXGI", "synchronized resize returned to flip presentation", cause);
    p->queue.endDrag();
    HRESULT hr = p->queue.attachDrag();
    p->queue.releaseDrag();
    if (FAILED(hr)) return hr;
    return p->queue.resize(width, height);
}

RuneWinVideoTree rune_dxgi_video_tree(const RuneDXGIPresenter *p) {
    if (!rune_dxgi_hardware_visual(p)) return {};
    return {p->queue.videoDevice(), p->queue.videoRoot(), p->queue.uiVisual()};
}

int rune_dxgi_video_vrr_guard(const RuneDXGIPresenter *p) {
    return p && p->vrrGuard;
}

void rune_dxgi_close(RuneDXGIPresenter *p, int current) {
    if (!p) return;
    if (p->interop) rune_present_interop_destroy(p->interop, current != 0);
    delete p;
}

int rune_dxgi_uses_visual(const RuneDXGIPresenter *p) { return p && p->composition; }
int rune_dxgi_is_warp(const RuneDXGIPresenter *p) { return p && p->whole == RUNE_DXGI_WARP; }

int rune_dxgi_valid(const RuneDXGIPresenter *p) {
    if (!p || !p->interop) return 0;
    auto *chain = p->queue.statisticsChain();
    ComPtr<ID3D11Device> device;
    if (!chain || FAILED(chain->GetDevice(IID_PPV_ARGS(&device))) || !device ||
        FAILED(device->GetDeviceRemovedReason())) return 0;
    if (!p->composition) return 1;
    auto *composition = p->queue.videoDevice();
    BOOL valid = FALSE;
    return composition && SUCCEEDED(composition->CheckDeviceState(&valid)) && valid;
}

int rune_dxgi_prepare(RuneDXGIPresenter *p, int32_t *configuration) {
    RECT client{};
    if (!GetClientRect(p->window, &client)) return -1;
    if (client.right <= 0 || client.bottom <= 0) return 0;
    UINT w = client.right, h = client.bottom;
    // The two swap chains have independent extents. Recheck the normal
    // surface on exit even when the interop target already has the new size.
    HRESULT hr;
    if (p->queue.dragActive()) {
        hr = p->queue.resizeDrag(w, h);
        if (FAILED(hr)) hr = abandonDrag(p, hr, w, h);
    } else {
        hr = p->queue.resize(w, h);
    }
    if (SUCCEEDED(hr) && (w != p->width || h != p->height) && !rune_present_interop_resize(p->interop, w, h))
        hr = E_FAIL;
    // Report configuration independently of acquisition. A valid resize
    // can wait for its frame slot, and a rejected resize may fall back to WGL.
    if (configuration) *configuration = FAILED(hr) ? (int32_t)hr : S_OK;
    if (FAILED(hr)) {
        rune_dxgi_report("WGL", "resize", hr);
        return -1;
    }
    p->width = w;
    p->height = h;
    if (!p->queue.dragActive() && !p->queue.take()) return 0;
    rune_present_interop_bind(p->interop);
    return 1;
}

int rune_dxgi_arm_next(RuneDXGIPresenter *p) { return p ? (p->queue.armAfterPresent() ? 1 : 0) : 1; }

int rune_dxgi_ready(RuneDXGIPresenter *p, ULONG_PTR token) { return p ? p->queue.awakened(token) : 0; }

int rune_dxgi_present_count(RuneDXGIPresenter *p, uint32_t *count) {
    auto *chain = p && !p->queue.dragActive() ? p->queue.statisticsChain() : nullptr;
    UINT value = 0;
    if (!chain || !count || FAILED(chain->GetLastPresentCount(&value))) return 0;
    *count = value;
    return 1;
}

// Older drivers can require one read to establish the statistics epoch.
// A retry that is still disjoint is transient. DirectComposition chains may
// expose only the media interface.
int rune_dxgi_stats(RuneDXGIPresenter *p, RuneWinFrameStatistics *out) {
    auto *chain = p && !p->queue.dragActive() ? p->queue.statisticsChain() : nullptr;
    if (!chain || !out) return -1;
    DXGI_FRAME_STATISTICS stats{};
    HRESULT result = chain->GetFrameStatistics(&stats);
    if (result == DXGI_ERROR_UNSUPPORTED) {
        ComPtr<IDXGISwapChainMedia> media;
        if (FAILED(chain->QueryInterface(IID_PPV_ARGS(&media)))) return -1;
        DXGI_FRAME_STATISTICS_MEDIA sample{};
        result = media->GetFrameStatisticsMedia(&sample);
        if (result == DXGI_ERROR_UNSUPPORTED) return -1;
        if (result == DXGI_ERROR_FRAME_STATISTICS_DISJOINT)
            result = media->GetFrameStatisticsMedia(&sample);
        if (FAILED(result)) return 0;
        stats.PresentCount = sample.PresentCount;
        stats.PresentRefreshCount = sample.PresentRefreshCount;
        stats.SyncRefreshCount = sample.SyncRefreshCount;
        stats.SyncQPCTime = sample.SyncQPCTime;
    } else {
        if (result == DXGI_ERROR_FRAME_STATISTICS_DISJOINT)
            result = chain->GetFrameStatistics(&stats);
        if (FAILED(result)) return 0;
    }
    LARGE_INTEGER now{}, frequency{};
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&frequency);
    *out = {stats.PresentCount, stats.PresentRefreshCount, stats.SyncRefreshCount,
            stats.SyncQPCTime.QuadPart, now.QuadPart, frequency.QuadPart};
    return 1;
}

int rune_dxgi_copy_buffers(RuneDXGIPresenter *p, int width, int height) {
    if (!p || p->whole != RUNE_DXGI_PARTIAL || (UINT)width != p->width || (UINT)height != p->height) return 0;
    return (int)p->queue.copyRingBuffers();
}

int rune_dxgi_present(RuneDXGIPresenter *p, int width, int height, const int32_t *rects, int count, int vsync) {
    return rune_dxgi_present_copy(p, width, height, rects, count, vsync, nullptr, 0);
}

int rune_dxgi_present_copy(RuneDXGIPresenter *p, int width, int height, const int32_t *rects, int count,
                           int vsync, const int32_t *copies, int copy_count) {
    RECT dirty[8]{};
    UINT n = 0;
    if (p->whole == RUNE_DXGI_PARTIAL && !p->queue.needsWholeFrame() &&
        (UINT)width == p->width && (UINT)height == p->height) {
        if (count == 0) {
            dirty[0] = {0, 0, 1, 1};
            n = 1;
        } else if (rects && count > 0 && count <= 8) {
            n = static_cast<UINT>(count);
            for (UINT i = 0; i < n; ++i) {
                const int32_t *r = rects + i * 4;
                if (r[0] < 0 || r[1] < 0 || r[2] <= r[0] || r[3] <= r[1] || r[2] > width || r[3] > height) {
                    n = 0;
                    break;
                }
                dirty[i] = {r[0], r[1], r[2], r[3]};
            }
        }
    }
    ID3D11Texture2D *source = rune_present_interop_copy(p->interop, dirty, n);
    if (source && p->queue.dragActive()) {
        HRESULT drag = p->queue.presentDrag(source);
        if (drag == S_OK) return 1;
        if (FAILED(abandonDrag(p, drag, p->width, p->height))) source = nullptr;
    }
    RECT restore[8]{};
    UINT restoreCount = 0;
    if (n && copies && copy_count > 0 && copy_count <= 8 && rune_dxgi_copy_buffers(p, width, height)) {
        restoreCount = (UINT)copy_count;
        for (UINT i = 0; i < restoreCount; ++i) {
            const int32_t *r = copies + i * 4;
            if (r[0] < 0 || r[1] < 0 || r[2] <= r[0] || r[3] <= r[1] || r[2] > width || r[3] > height) {
                restoreCount = 0;
                break;
            }
            restore[i] = {r[0], r[1], r[2], r[3]};
        }
    }
    HRESULT hr = source ? p->queue.present(source, dirty, n, vsync != 0, restore, restoreCount) : E_FAIL;
    if (p->composition ? hr == S_OK : SUCCEEDED(hr)) return 1;
    rune_dxgi_report(p->overGdi ? "GDI" : "WGL", source ? "DXGI presentation" : "shared GPU frame copy", hr);
    p->queue.hide();
    if (!p->overGdi) rune_present_interop_fallback(p->interop);
    return 0;
}
#endif
