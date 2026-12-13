#include "WinRTAnchor.hpp"
#include <cassert>
#include <string>
#include <thread>
#include <vector>

using namespace rune_windows;

struct Platform {
    bool mta = true;
    uintptr_t cookie = 42;
    uintptr_t handles[2] = {1, 2};
    bool allow[2] = {true, true};
    int acquired = 0;
    std::vector<std::wstring> loaded;
    std::vector<uintptr_t> pinned;

    bool acquireMTA(uintptr_t &value) {
        assert(loaded.empty() && pinned.empty());
        ++acquired;
        value = cookie;
        return mta;
    }
    uintptr_t loadSystem(const wchar_t *name) {
        assert(acquired == 1);
        size_t index = loaded.size();
        assert(index < 2);
        loaded.push_back(name);
        return handles[index];
    }
    bool pin(uintptr_t value) {
        assert(value == 1 || value == 2);
        pinned.push_back(value);
        return allow[value - 1];
    }
};

int main() {
    {
        WinRTAnchor slot;
        Platform platform;
        std::vector<std::thread> readers;
        for (int i = 0; i < 64; ++i) {
            readers.emplace_back([&] {
                auto result = slot.ensure(platform);
                assert(result.anchored && result.cookie == 42);
                assert(result.appCore == ModulePin::pinned && result.ui == ModulePin::pinned);
            });
        }
        for (auto &thread : readers) thread.join();
        assert(platform.acquired == 1);
        assert((platform.loaded == std::vector<std::wstring>{L"twinapi.appcore.dll", L"Windows.UI.dll"}));
        assert((platform.pinned == std::vector<uintptr_t>{1, 2}));
    }
    {
        WinRTAnchor slot;
        Platform platform;
        platform.cookie = 0;
        platform.handles[0] = 0;
        auto result = slot.ensure(platform);
        assert(result.anchored && result.cookie == 0);
        assert(result.appCore == ModulePin::missing && result.ui == ModulePin::pinned);
        assert((platform.pinned == std::vector<uintptr_t>{2}));
    }
    {
        WinRTAnchor slot;
        Platform platform;
        platform.mta = false;
        platform.allow[0] = false;
        auto result = slot.ensure(platform);
        assert(!result.anchored && result.appCore == ModulePin::held && result.ui == ModulePin::pinned);
        assert((platform.pinned == std::vector<uintptr_t>{1, 2}));
    }
}
