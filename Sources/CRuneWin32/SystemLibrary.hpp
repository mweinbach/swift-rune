#pragma once
#include <cwchar>
#include <functional>
#include <map>
#include <mutex>
#include <string>

#ifdef _WIN32
#include <windows.h>
#endif

namespace RuneSystemLibrary {
inline bool validName(const wchar_t *name, size_t length) {
    if (!name || !length) return false;
    for (size_t i = 0; i < length; ++i) {
        if (!name[i] || name[i] == L'/' || name[i] == L'\\' || name[i] == L':') return false;
    }
    return true;
}

// The loader may call back into Rune. Run load and release outside the
// cache lock, including when two threads race to load the same DLL.
template<typename Handle>
class Cache {
    std::mutex lock;
    std::map<std::wstring, Handle, std::less<>> modules;

public:
    template<typename Load, typename Release>
    Handle getOrLoad(const wchar_t *name, Load load, Release release) {
        if (!name) return Handle{};
        const size_t length = std::wcslen(name);
        if (!validName(name, length)) return Handle{};

        // Borrow a lowercase name on a cache hit. Fold only ASCII capitals.
        std::wstring folded;
        const wchar_t *key = name;
        for (size_t i = 0; i < length; ++i) {
            if (name[i] < L'A' || name[i] > L'Z') continue;
            if (folded.empty()) folded.assign(name, length);
            folded[i] = static_cast<wchar_t>(name[i] + L'a' - L'A');
            key = folded.c_str();
        }
        {
            std::lock_guard<std::mutex> guard(lock);
            const auto found = modules.find(key);
            if (found != modules.end()) return found->second;
        }

        const Handle fresh = load(name);
        if (!fresh) return Handle{};
        Handle winner;
        {
            std::lock_guard<std::mutex> guard(lock);
            const auto slot = modules.emplace(key, fresh);
            if (slot.second) return fresh;
            winner = slot.first->second;
        }
        release(fresh);
        return winner;
    }
};

#ifdef _WIN32
// One loader reference per successful module remains valid for the process
// lifetime. No loader calls are made by static destructors.
inline HMODULE load(const wchar_t *name) {
    static Cache<HMODULE> modules;
    return modules.getOrLoad(name, [](const wchar_t *file) {
        return LoadLibraryExW(file, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    }, [](HMODULE duplicate) { FreeLibrary(duplicate); });
}
#endif
}
