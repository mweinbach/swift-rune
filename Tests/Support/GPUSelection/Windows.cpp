#include "../../../Sources/CRuneWin32/AdapterPicker.hpp"
#include "../../../Sources/CRuneWin32/DXGIFactory.hpp"
#include "../../../Sources/CRuneWin32/D3D12Removal.hpp"
#include "../../../Sources/CRuneWin32/PresentGuard.h"
#include "../../../Sources/CRuneWin32/SystemLibrary.hpp"
#include <d3d11.h>
#include <cassert>
#include <cstdio>
using Microsoft::WRL::ComPtr;

int main() {
    using RuneSystemLibrary::load;
    assert(!load(nullptr) && !load(L"") && !load(L"../dxgi.dll") && !load(L"C:dxgi.dll"));
    assert(!RuneSystemLibrary::validName(L"x\\0y", 3));
    HMODULE d3d = load(L"D3D11.DLL");
    assert(d3d && d3d == load(L"d3d11.dll") && GetProcAddress(d3d, "D3D11CreateDevice"));
    HMODULE dcomp = load(L"dcomp.dll");
    assert(dcomp && dcomp == load(L"DCOMP.DLL"));
    wchar_t loadedPath[MAX_PATH + 1]{}, system32[MAX_PATH + 1]{};
    DWORD loadedPathLength = GetModuleFileNameW(dcomp, loadedPath, MAX_PATH);
    UINT directoryLength = GetSystemDirectoryW(system32, MAX_PATH);
    assert(loadedPathLength && loadedPathLength < MAX_PATH && directoryLength && directoryLength < MAX_PATH);
    const std::wstring expected = std::wstring(system32, directoryLength) + L"\\dcomp.dll";
    assert(CompareStringOrdinal(loadedPath, static_cast<int>(loadedPathLength), expected.c_str(), -1, TRUE) == CSTR_EQUAL);
    assert(GetProcAddress(dcomp, "DCompositionCreateDevice2"));
    RuneSystemLibrary::Cache<int> simulated;
    int released = 0;
    const auto fail = [](const wchar_t *) { return 0; };
    const auto unexpected = [](int) { assert(false); };
    assert(!simulated.getOrLoad(L"dxgi.dll", fail, unexpected));
    int winner = simulated.getOrLoad(L"DXGI.DLL", [&](const wchar_t *) {
        int nested = simulated.getOrLoad(L"dxgi.dll", [](const wchar_t *) { return 1; }, unexpected);
        assert(nested == 1);
        return 2;
    }, [&](int duplicate) {
        released = duplicate;
        assert(simulated.getOrLoad(L"Dxgi.dll", fail, unexpected) == 1);
    });
    assert(winner == 1 && released == 2);
    unsigned haswell = 0;
    for (unsigned device = 0; device <= 0xffff; ++device) haswell += rune_dxgi_haswell(device);
    assert(haswell == 60 && rune_dxgi_haswell(0x0412) && !rune_dxgi_haswell(0x10412));
    assert(rune_dxgi_guard(0x8086, 0x0412, 0, 0) == RUNE_DXGI_LEGACY_INTEL);
    assert(rune_dxgi_guard(0x8086, 0x1912, 20, 0) == RUNE_DXGI_LEGACY_INTEL);
    assert(rune_dxgi_guard(0x8086, 0x1912, 21, 0) == RUNE_DXGI_PARTIAL);
    assert(rune_dxgi_guard(0x10de, 0x0412, 20, 0) == RUNE_DXGI_PARTIAL);
    assert(rune_dxgi_guard(0x1414, 0x008c, 0, 0) == RUNE_DXGI_WARP);
    assert(rune_dxgi_guard(0, 0, 0, 1) == RUNE_DXGI_WARP);
    ComPtr<IDXGIFactory1> factory;
    assert(SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))));
    assert(factory->IsCurrent());
    ComPtr<IDXGIFactory1> cached, reused;
    assert(SUCCEEDED(RuneDXGIFactory::current(cached)) && cached->IsCurrent());
    assert(SUCCEEDED(RuneDXGIFactory::current(reused)) && reused.Get() == cached.Get());
    ComPtr<IDXGIAdapter1> adapter;
    const char *reason = nullptr;
    assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), nullptr, true, adapter, reason)));
    DXGI_ADAPTER_DESC1 desc{};
    assert(SUCCEEDED(adapter->GetDesc1(&desc)));
    printf("desktop selection: %s; %s; PCI %04x:%04x\n", reason, RuneAdapterPicker::lowerUTF8(desc.Description).c_str(), desc.VendorId, desc.DeviceId);
    auto displays = RuneAdapterPicker::displays();
    if (!displays.empty() && displays.front().vendor == desc.VendorId && displays.front().device == desc.DeviceId)
        assert(!strcmp(reason, "desktop display"));
    POINT origin{};
    HMONITOR primary = MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
    if (primary) {
        assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), nullptr, true, adapter, reason, primary)));
        printf("existing WGL window monitor choice: %s\n", reason);
    }
    SetEnvironmentVariableW(L"WGPU_ADAPTER_NAME", desc.Description);
    assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), nullptr, false, adapter, reason)) && !strcmp(reason, "WGPU_ADAPTER_NAME"));
    SetEnvironmentVariableW(L"WGPU_ADAPTER_NAME", L"no-such-rune-adapter");
    SetEnvironmentVariableW(L"WGPU_POWER_PREF", L"high");
    assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), nullptr, true, adapter, reason)) && !strcmp(reason, "WGPU_POWER_PREF"));
    assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), &desc.AdapterLuid, true, adapter, reason)) && !strcmp(reason, "WGL surface LUID"));
    LUID missing{0xffffFFFFu, -1};
    assert(FAILED(RuneAdapterPicker::choose(factory.Get(), &missing, true, adapter, reason)) && !adapter);
    SetEnvironmentVariableW(L"WGPU_ADAPTER_NAME", nullptr);
    SetEnvironmentVariableW(L"WGPU_POWER_PREF", nullptr);
    assert(SUCCEEDED(RuneAdapterPicker::choose(factory.Get(), nullptr, false, adapter, reason)));
    RuneD3D12Removal watch;
    assert(!watch.removed());
    if (HMODULE module = LoadLibraryExW(L"d3d12.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32)) {
        const auto create = reinterpret_cast<decltype(&D3D12CreateDevice)>(GetProcAddress(module, "D3D12CreateDevice"));
        ComPtr<ID3D12Device> candidate;
        if (create && SUCCEEDED(create(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&candidate)))) {
            watch.watch(candidate.Get());
            assert(!watch.removed());
            watch.watch(nullptr);
        }
    }
    ComPtr<ID3D11Device> device;
    assert(SUCCEEDED(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &device, nullptr, nullptr)));
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> actual;
    DXGI_ADAPTER_DESC selected{};
    assert(SUCCEEDED(device.As(&dxgi)) && SUCCEEDED(dxgi->GetAdapter(&actual)) && SUCCEEDED(actual->GetDesc(&selected)));
    assert(SUCCEEDED(adapter->GetDesc1(&desc)));
    assert(desc.AdapterLuid.LowPart == selected.AdapterLuid.LowPart && desc.AdapterLuid.HighPart == selected.AdapterLuid.HighPart);
    printf("actual D3D11 device LUID %08lx:%08lx by %s; name, power and required LUID checks passed\n", selected.AdapterLuid.HighPart, selected.AdapterLuid.LowPart, reason);
}
