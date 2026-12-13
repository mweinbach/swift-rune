#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif

#include <windows.h>
#include <dwrite.h>
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <cmath>
#include <cstring>
#include <vector>

#include "CRuneWin32.h"
#include "SystemLibrary.hpp"
#include "DXGIFactory.hpp"
#include "PresentGuard.h"

using Microsoft::WRL::ComPtr;

namespace {

typedef HRESULT (WINAPI *GetDpiForMonitorFn)(HMONITOR, int, UINT *, UINT *);
typedef HRESULT (WINAPI *DWriteCreateFactoryFn)(DWRITE_FACTORY_TYPE, REFIID, IUnknown **);

template<typename Fn>
Fn loadSystemProc(const wchar_t *dllName, const char *procName) {
    HMODULE mod = RuneSystemLibrary::load(dllName);
    if (!mod) return nullptr;
    return reinterpret_cast<Fn>(GetProcAddress(mod, procName));
}

IDWriteFactory *sharedDWriteFactory() {
    static const ComPtr<IDWriteFactory> factory = [] {
        ComPtr<IDWriteFactory> result;
        auto createFn = loadSystemProc<DWriteCreateFactoryFn>(L"dwrite.dll", "DWriteCreateFactory");
        if (createFn) {
            createFn(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                     reinterpret_cast<IUnknown **>(result.GetAddressOf()));
        }
        return result;
    }();
    return factory.Get();
}

void queryMonitorClearType(HMONITOR hmon, RuneWinDisplayRenderingInfo *out) {
    BOOL spiSmoothing = TRUE;
    bool spiSmoothingKnown = SystemParametersInfoW(SPI_GETFONTSMOOTHING, 0, &spiSmoothing, 0) != 0;
    UINT spiType = 0;
    bool spiTypeKnown = SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE, 0, &spiType, 0) != 0;
    UINT spiOrient = FE_FONTSMOOTHINGORIENTATIONRGB;
    bool spiOrientKnown = SystemParametersInfoW(SPI_GETFONTSMOOTHINGORIENTATION, 0, &spiOrient, 0) != 0;
    UINT spiContrast = 0;
    bool spiContrastKnown = SystemParametersInfoW(SPI_GETFONTSMOOTHINGCONTRAST, 0, &spiContrast, 0) != 0;

    bool haveDWrite = false;
    if (IDWriteFactory *factory = sharedDWriteFactory()) {
        ComPtr<IDWriteRenderingParams> params;
        if (SUCCEEDED(factory->CreateMonitorRenderingParams(hmon, params.GetAddressOf())) && params) {
            haveDWrite = true;
            const DWRITE_PIXEL_GEOMETRY geom = params->GetPixelGeometry();
            switch (geom) {
            case DWRITE_PIXEL_GEOMETRY_FLAT:
                out->pixel_geometry = 1;
                break;
            case DWRITE_PIXEL_GEOMETRY_RGB:
                out->pixel_geometry = 2;
                break;
            case DWRITE_PIXEL_GEOMETRY_BGR:
                out->pixel_geometry = 3;
                break;
            default:
                out->pixel_geometry = 0;
                break;
            }
            const FLOAT ctLevel = params->GetClearTypeLevel();
            out->cleartype_enabled = (ctLevel > 0.0f && geom != DWRITE_PIXEL_GEOMETRY_FLAT) ? 1 : 0;
            const FLOAT gamma = params->GetGamma();
            if (std::isfinite(gamma) && gamma > 0.0f) {
                out->text_gamma = gamma;
            }
            const FLOAT contrast = params->GetEnhancedContrast();
            if (std::isfinite(contrast) && contrast >= 0.0f) {
                out->enhanced_contrast = contrast;
            }
        }
    }

    if (!haveDWrite) {
        if (spiSmoothingKnown && !spiSmoothing) {
            out->cleartype_enabled = 0;
            out->pixel_geometry = 1;
        } else if (spiTypeKnown && spiType != FE_FONTSMOOTHINGCLEARTYPE) {
            out->cleartype_enabled = 0;
            out->pixel_geometry = 1;
        } else if (spiTypeKnown && spiType == FE_FONTSMOOTHINGCLEARTYPE) {
            out->cleartype_enabled = 1;
            if (spiOrientKnown) {
                out->pixel_geometry = (spiOrient == FE_FONTSMOOTHINGORIENTATIONBGR) ? 3 : 2;
            } else {
                out->pixel_geometry = 2;
            }
        }
    } else if (spiSmoothingKnown && !spiSmoothing) {
        out->cleartype_enabled = 0;
        out->pixel_geometry = 1;
    }

    if (out->text_gamma <= 0.0f && spiContrastKnown && spiContrast >= 1000 && spiContrast <= 2200) {
        out->text_gamma = static_cast<float>(spiContrast) / 1000.0f;
    }
}

void queryDisplayConfig(const WCHAR *gdiDeviceName, RuneWinDisplayRenderingInfo *out) {
    UINT32 pathCount = 0;
    UINT32 modeCount = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathCount, &modeCount) != ERROR_SUCCESS || pathCount == 0) {
        return;
    }
    std::vector<DISPLAYCONFIG_PATH_INFO> paths(pathCount);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(modeCount);
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathCount, paths.data(), &modeCount, modes.data(), nullptr) != ERROR_SUCCESS) {
        return;
    }
    for (UINT32 i = 0; i < pathCount; ++i) {
        const auto &path = paths[i];
        DISPLAYCONFIG_SOURCE_DEVICE_NAME sourceName{};
        sourceName.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        sourceName.header.size = sizeof(sourceName);
        sourceName.header.adapterId = path.sourceInfo.adapterId;
        sourceName.header.id = path.sourceInfo.id;
        if (DisplayConfigGetDeviceInfo(&sourceName.header) != ERROR_SUCCESS) {
            continue;
        }
        if (_wcsicmp(sourceName.viewGdiDeviceName, gdiDeviceName) != 0) {
            continue;
        }

        DISPLAYCONFIG_TARGET_DEVICE_NAME targetName{};
        targetName.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
        targetName.header.size = sizeof(targetName);
        targetName.header.adapterId = path.targetInfo.adapterId;
        targetName.header.id = path.targetInfo.id;
        if (DisplayConfigGetDeviceInfo(&targetName.header) == ERROR_SUCCESS) {
            if (targetName.monitorFriendlyDeviceName[0] != L'\0') {
                WideCharToMultiByte(CP_UTF8, 0, targetName.monitorFriendlyDeviceName, -1,
                                    out->friendly_name, static_cast<int>(sizeof(out->friendly_name)), nullptr, nullptr);
                out->friendly_name[sizeof(out->friendly_name) - 1] = '\0';
            }
            switch (targetName.outputTechnology) {
            case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INTERNAL:
            case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_LVDS:
            case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_DISPLAYPORT_EMBEDDED:
            case DISPLAYCONFIG_OUTPUT_TECHNOLOGY_UDI_EMBEDDED:
                out->is_built_in = 1;
                break;
            default:
                out->is_built_in = 0;
                break;
            }
        }

        DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO colorInfo{};
        colorInfo.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO;
        colorInfo.header.size = sizeof(colorInfo);
        colorInfo.header.adapterId = path.targetInfo.adapterId;
        colorInfo.header.id = path.targetInfo.id;
        if (DisplayConfigGetDeviceInfo(&colorInfo.header) == ERROR_SUCCESS) {
            out->supports_wide_color = (colorInfo.advancedColorSupported || colorInfo.wideColorEnforced) ? 1 : 0;
            out->hdr_enabled = colorInfo.advancedColorEnabled ? 1 : 0;
        }
        break;
    }
}

void queryDXGIOutput6(HMONITOR hmon, RuneWinDisplayRenderingInfo *out) {
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(RuneDXGIFactory::current(factory))) return;

    for (UINT a = 0;; ++a) {
        ComPtr<IDXGIAdapter1> adapter;
        if (FAILED(factory->EnumAdapters1(a, &adapter))) break;
        if (!adapter) continue;
        for (UINT o = 0;; ++o) {
            ComPtr<IDXGIOutput> output;
            if (FAILED(adapter->EnumOutputs(o, &output))) break;
            if (!output) continue;
            DXGI_OUTPUT_DESC desc{};
            if (FAILED(output->GetDesc(&desc)) || desc.Monitor != hmon) continue;
            ComPtr<IDXGIOutput6> output6;
            if (SUCCEEDED(output.As(&output6)) && output6) {
                DXGI_OUTPUT_DESC1 desc1{};
                if (SUCCEEDED(output6->GetDesc1(&desc1))) {
                    if (std::isfinite(desc1.MinLuminance) && desc1.MinLuminance > 0.0f) {
                        out->min_luminance_nits = desc1.MinLuminance;
                    }
                    if (std::isfinite(desc1.MaxLuminance) && desc1.MaxLuminance > 0.0f) {
                        out->max_luminance_nits = desc1.MaxLuminance;
                    }
                    if (desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 ||
                        desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709) {
                        out->hdr_enabled = 1;
                        out->supports_wide_color = 1;
                    }
                }
            }
            return;
        }
    }
}

} // namespace

extern "C" int32_t rune_win_display_rendering_info_for_monitor(uint64_t monitor, RuneWinDisplayRenderingInfo *out) {
    if (!monitor || !out) return 0;
    std::memset(out, 0, sizeof(*out));
    out->scale = 1.0;
    out->is_built_in = -1;
    out->hdr_enabled = -1;
    out->cleartype_enabled = -1;
    out->text_gamma = -1.0f;
    out->enhanced_contrast = -1.0f;
    out->min_luminance_nits = -1.0f;
    out->max_luminance_nits = -1.0f;

    HMONITOR hmon = reinterpret_cast<HMONITOR>(static_cast<uintptr_t>(monitor));
    DPI_AWARENESS_CONTEXT previous = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(hmon, reinterpret_cast<MONITORINFO *>(&info))) {
        if (previous) SetThreadDpiAwarenessContext(previous);
        return 0;
    }

    UINT effectiveX = GetDpiForSystem(), effectiveY = effectiveX;
    static auto getDpiForMonitor = loadSystemProc<GetDpiForMonitorFn>(L"shcore.dll", "GetDpiForMonitor");
    if (getDpiForMonitor) {
        if (SUCCEEDED(getDpiForMonitor(hmon, 0 /* MDT_EFFECTIVE_DPI */, &effectiveX, &effectiveY)) && effectiveX > 0) {
            out->scale = static_cast<double>(effectiveX) / 96.0;
        }
        UINT rawX = 0, rawY = 0;
        if (SUCCEEDED(getDpiForMonitor(hmon, 2 /* MDT_RAW_DPI */, &rawX, &rawY)) && rawX > 0 && rawY > 0) {
            out->ppi = 0.5 * (static_cast<double>(rawX) + static_cast<double>(rawY));
        }
    } else if (effectiveX > 0) {
        out->scale = static_cast<double>(effectiveX) / 96.0;
    }

    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    if (EnumDisplaySettingsW(info.szDevice, ENUM_CURRENT_SETTINGS, &mode)) {
        if (mode.dmDisplayFrequency > 1) {
            out->refresh_hz = static_cast<double>(mode.dmDisplayFrequency);
        }
        if (mode.dmFields & DM_DISPLAYORIENTATION) {
            switch (mode.dmDisplayOrientation) {
            case DMDO_90: out->rotation_degrees = 90; break;
            case DMDO_180: out->rotation_degrees = 180; break;
            case DMDO_270: out->rotation_degrees = 270; break;
            default: out->rotation_degrees = 0; break;
            }
        }
    }

    queryMonitorClearType(hmon, out);
    queryDisplayConfig(info.szDevice, out);
    queryDXGIOutput6(hmon, out);

    if (out->friendly_name[0] == '\0') {
        WideCharToMultiByte(CP_UTF8, 0, info.szDevice, -1,
                            out->friendly_name, static_cast<int>(sizeof(out->friendly_name)), nullptr, nullptr);
        out->friendly_name[sizeof(out->friendly_name) - 1] = '\0';
    }

    if (previous) SetThreadDpiAwarenessContext(previous);
    return 1;
}

extern "C" int32_t rune_win_text_pixel_geometry(uintptr_t monitor) {
    if (IDWriteFactory *factory = sharedDWriteFactory()) {
        ComPtr<IDWriteRenderingParams> params;
        HRESULT status = monitor
            ? factory->CreateMonitorRenderingParams(reinterpret_cast<HMONITOR>(monitor), params.GetAddressOf())
            : factory->CreateRenderingParams(params.GetAddressOf());
        if (SUCCEEDED(status) && params) return static_cast<int32_t>(params->GetPixelGeometry());
    }
    if (monitor) return -1;
    BOOL enabled = FALSE;
    if (!SystemParametersInfoW(SPI_GETFONTSMOOTHING, 0, &enabled, 0)) return -1;
    if (!enabled) return DWRITE_PIXEL_GEOMETRY_FLAT;
    UINT type = 0, order = FE_FONTSMOOTHINGORIENTATIONRGB;
    if (!SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE, 0, &type, 0) ||
        !SystemParametersInfoW(SPI_GETFONTSMOOTHINGORIENTATION, 0, &order, 0)) return -1;
    if (type != FE_FONTSMOOTHINGCLEARTYPE) return DWRITE_PIXEL_GEOMETRY_FLAT;
    return order == FE_FONTSMOOTHINGORIENTATIONBGR ? DWRITE_PIXEL_GEOMETRY_BGR : DWRITE_PIXEL_GEOMETRY_RGB;
}

// Enumerate adapters without opening a D3D device. WARP can appear
// headless without the software flag, so check its PCI identifiers too.
extern "C" int32_t rune_win_dxgi_has_hardware_adapter(void) {
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(RuneDXGIFactory::current(factory)) || !factory) return -1;
    for (UINT i = 0;; ++i) {
        ComPtr<IDXGIAdapter1> adapter;
        HRESULT result = factory->EnumAdapters1(i, &adapter);
        if (result == DXGI_ERROR_NOT_FOUND) return 0;
        if (FAILED(result) || !adapter) return -1;
        DXGI_ADAPTER_DESC1 description{};
        if (FAILED(adapter->GetDesc1(&description))) return -1;
        // Legacy Haswell adapters cannot provide the D3D feature level
        // needed for hardware handover, even if DXGI marks them as hardware.
        if (rune_dxgi_guard(description.VendorId, description.DeviceId, 0,
                            (description.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0) == RUNE_DXGI_PARTIAL)
            return 1;
    }
}

extern "C" int32_t rune_win_display_rendering_info(RuneWinWindow *window, RuneWinDisplayRenderingInfo *out) {
    if (!window || !out) return 0;
    HWND hwnd = static_cast<HWND>(rune_win_hwnd(window));
    if (!hwnd) return 0;
    HMONITOR hmon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    if (!hmon) return 0;
    return rune_win_display_rendering_info_for_monitor(static_cast<uint64_t>(reinterpret_cast<uintptr_t>(hmon)), out);
}
#endif
