// Standalone live DWM probe: cl /EHsc DisplayGrid.cpp
#define NOMINMAX
#include <windows.h>
#include <dwmapi.h>
#include <cmath>
#include <cstdio>
#include "../../../Sources/CRuneMedia/WindowsVideoClock.cpp"

int main() {
    auto dll = LoadLibraryW(L"dwmapi.dll");
    auto timing = dll ? reinterpret_cast<decltype(&DwmGetCompositionTimingInfo)>(
        GetProcAddress(dll, "DwmGetCompositionTimingInfo")) : nullptr;
    DWM_TIMING_INFO info{};
    info.cbSize = sizeof(info);
    LARGE_INTEGER frequency;
    if (!timing || FAILED(timing(nullptr, &info)) || !QueryPerformanceFrequency(&frequency) ||
        !info.qpcRefreshPeriod) {
        std::fprintf(stderr, "DWM timing unavailable in this desktop session\n");
        return 2;
    }
    LARGE_INTEGER current;
    if (!QueryPerformanceCounter(&current)) return 2;
    const auto expected = rune_media_grid_from_raw(2000000000ull, current.QuadPart, frequency.QuadPart,
                                                    info.qpcVBlank, info.qpcRefreshPeriod,
                                                    info.rateRefresh.uiNumerator, info.rateRefresh.uiDenominator);
    if (!expected.period_ns) return 2;
    const double period = double(expected.period_ns) / 1e9;
    if (std::fabs(rune_media_refresh_period() - period) > 0.0001) return 3;

    // Compare both public calculations to the real cached DWM anchor using a
    // separate QPC measurement. A VM may change vblank phase between DWM reads;
    // the player intentionally uses one reading for a full second.
    int onGrid = 0, wakeOnGrid = 0;
    for (int i = 0; i < 100; ++i) {
        LARGE_INTEGER before, after;
        uint64_t sampledAt;
        const auto anchor = sample(sampledAt);
        using namespace std::chrono;
        const auto startNs = static_cast<uint64_t>(duration_cast<nanoseconds>(
            steady_clock::now().time_since_epoch()).count());
        QueryPerformanceCounter(&before);
        const double lead = rune_media_present_lead();
        const double wake = rune_media_refresh_wake(0.040);
        QueryPerformanceCounter(&after);
        if (lead <= 0.00199 || lead > 0.00201 + period) return 4;
        if (!anchor.period_ns || anchor.read_ns > startNs || startNs - anchor.read_ns > 1000000000ull) return 6;
        const double start = startNs >= anchor.vblank_ns ? double(startNs - anchor.vblank_ns) / 1e9
                                                        : -double(anchor.vblank_ns - startNs) / 1e9;
        const double cost = double(after.QuadPart - before.QuadPart) / frequency.QuadPart;
        if (std::fabs(std::remainder(start + lead, period)) < cost + 0.0005) ++onGrid;
        const double presentation = wake + 0.002 + period * 0.5;
        if (presentation >= 0.040 - cost && presentation <= 0.040 + period + cost &&
            std::fabs(std::remainder(start + presentation, period)) < cost + 0.0005) ++wakeOnGrid;
        Sleep(2);
    }
    std::printf("DWM refresh %.3f Hz, %d/100 snapped display targets, %d/100 picture deadlines\n",
                1.0 / period, onGrid, wakeOnGrid);
    return onGrid >= 95 && wakeOnGrid >= 95 ? 0 : 5;
}
