#ifdef _WIN32
#include "include/RuneVideoClock.h"
#include <windows.h>
#include <dwmapi.h>
#include <chrono>
#include <cmath>
#include <mutex>

namespace {

RuneMediaGrid readGrid(uint64_t now) {
    static auto timing = []() -> decltype(&DwmGetCompositionTimingInfo) {
        HMODULE dll = LoadLibraryExW(L"dwmapi.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return dll ? reinterpret_cast<decltype(&DwmGetCompositionTimingInfo)>(
            GetProcAddress(dll, "DwmGetCompositionTimingInfo")) : nullptr;
    }();
    DWM_TIMING_INFO info{};
    info.cbSize = sizeof(info);
    LARGE_INTEGER clock, frequency;
    if (!timing || FAILED(timing(nullptr, &info)) || !QueryPerformanceCounter(&clock) ||
        !QueryPerformanceFrequency(&frequency)) return {now, 0, 0};
    return rune_media_grid_from_raw(now, clock.QuadPart, frequency.QuadPart,
                                    info.qpcVBlank, info.qpcRefreshPeriod,
                                    info.rateRefresh.uiNumerator, info.rateRefresh.uiDenominator);
}

RuneMediaGrid sample(uint64_t &now) {
    static std::mutex lock;
    static bool checked = false;
    static RuneMediaGrid saved{};
    std::lock_guard<std::mutex> guard(lock);
    using namespace std::chrono;
    now = static_cast<uint64_t>(duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count());
    // Cache both success and failure. A disconnected monitor must not leave an
    // obsolete high-refresh grid in use or trigger DWM queries every frame.
    if (!checked || rune_media_grid_due(saved, now)) {
        saved = readGrid(now);
        checked = true;
    }
    return saved;
}
} // namespace

double rune_media_present_lead(void) {
    uint64_t now;
    auto grid = sample(now);
    return double(rune_media_grid_snap(grid, now) - now) / 1e9;
}

double rune_media_refresh_period(void) {
    uint64_t now;
    return double(rune_media_grid_period(sample(now))) / 1e9;
}

double rune_media_refresh_wake(double seconds_until_picture) {
    uint64_t now;
    const auto grid = sample(now);
    if (!std::isfinite(seconds_until_picture)) return double(rune_media_grid_period(grid)) / 1e9;
    if (!grid.period_ns) return std::fmax(0.001, seconds_until_picture);
    const double period = double(grid.period_ns) / 1e9;
    const double sinceBlank = now >= grid.vblank_ns ? double(now - grid.vblank_ns) / 1e9
                                                   : -double(grid.vblank_ns - now) / 1e9;
    const double target = std::ceil((sinceBlank + seconds_until_picture) / period) * period;
    // Start between the two refreshes so snap selects target despite timer jitter.
    return std::fmax(0.001, target - sinceBlank - 0.002 - period * 0.5);
}
#endif
