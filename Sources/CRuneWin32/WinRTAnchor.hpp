#pragma once

#include <cstdint>
#include <mutex>

namespace rune_windows {

enum class ModulePin : int { missing = 0, held, pinned };

struct AnchorReport {
    bool anchored = false;
    std::uintptr_t cookie = 0;
    ModulePin appCore = ModulePin::missing;
    ModulePin ui = ModulePin::missing;
};

/// WinRT schedules work beyond an individual UI or media callback. Keep
/// the MTA and its two system libraries alive for the process lifetime.
/// Even a failed pin leaves the system-loader reference in force.
class WinRTAnchor {
    std::once_flag once;
    AnchorReport report;

    template<class Platform> static ModulePin pin(Platform &platform, const wchar_t *name) {
        auto module = platform.loadSystem(name);
        if (!module) return ModulePin::missing;
        return platform.pin(module) ? ModulePin::pinned : ModulePin::held;
    }

public:
    template<class Platform> AnchorReport ensure(Platform &platform) {
        std::call_once(once, [&] {
            report.anchored = platform.acquireMTA(report.cookie);
            report.appCore = pin(platform, L"twinapi.appcore.dll");
            report.ui = pin(platform, L"Windows.UI.dll");
        });
        return report;
    }
};

}
