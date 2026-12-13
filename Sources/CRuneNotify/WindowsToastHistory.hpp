#pragma once

#include <array>
#include <cstdint>
#include <cstddef>

namespace rune_notify {
constexpr std::size_t default_click_retention = 256;
constexpr std::size_t max_click_retention = 4096;

// A new AUMID may not have a per-app settings entry before its first
// successful post. Windows treats this specific absence as enabled.
inline std::int32_t resolve_setting(std::int32_t status, std::int32_t value) noexcept {
    if (static_cast<std::uint32_t>(status) == 0x80070490u) return 0; // HRESULT_FROM_WIN32(ERROR_NOT_FOUND)
    return status < 0 ? -1 : value;
}

/// Access is serialized by the caller. Removed handles are returned for
/// destruction outside the lock, since COM can reenter an app callback.
template<class Toast>
class ToastHistory {
    std::array<Toast*, max_click_retention> entries{};
    std::size_t count = 0, capacity = default_click_retention;

    Toast* erase(std::size_t index) noexcept {
        auto* removed = entries[index];
        --count;
        for (auto i = index; i < count; ++i) entries[i] = entries[i + 1];
        entries[count] = nullptr;
        return removed;
    }

public:
    std::size_t size() const noexcept { return count; }
    std::size_t limit() const noexcept { return capacity; }
    const Toast* find(const wchar_t* app, const wchar_t* tag) const noexcept {
        for (std::size_t i = 0; i < count; ++i) {
            if (entries[i]->matches(app, tag)) return entries[i];
        }
        return nullptr;
    }

    Toast* remove(const wchar_t* app, const wchar_t* tag) noexcept {
        for (std::size_t i = 0; i < count; ++i) {
            if (entries[i]->matches(app, tag)) return erase(i);
        }
        return nullptr;
    }

    // A delayed removal for one group must not retire a more recent
    // registration of the same tag in another group.
    Toast* remove_tag_in_group(const wchar_t* app, const wchar_t* tag, const wchar_t* group) noexcept {
        for (std::size_t i = 0; i < count; ++i) {
            if (entries[i]->matches(app, tag) && entries[i]->matches_group(app, group)) return erase(i);
        }
        return nullptr;
    }

    Toast* insert(const wchar_t* app, const wchar_t* tag, Toast* entry) noexcept {
        auto* displaced = remove(app, tag);
        if (count == capacity) displaced = erase(0);
        entries[count++] = entry;
        return displaced;
    }

    using Evictions = std::array<Toast*, max_click_retention>;

    std::size_t remove_group(const wchar_t* app, const wchar_t* group, Evictions& out) noexcept {
        std::size_t found = 0, kept = 0;
        for (std::size_t i = 0; i < count; ++i) {
            if (entries[i]->matches_group(app, group)) out[found++] = entries[i];
            else entries[kept++] = entries[i];
        }
        for (std::size_t i = kept; i < count; ++i) entries[i] = nullptr;
        count = kept;
        return found;
    }
    std::size_t set_limit(std::size_t requested, Evictions& out) noexcept {
        capacity = requested < 1 ? 1 : requested > max_click_retention ? max_click_retention : requested;
        if (count <= capacity) return 0;
        const auto excess = count - capacity;
        for (std::size_t i = 0; i < excess; ++i) out[i] = entries[i];
        for (std::size_t i = 0; i < capacity; ++i) entries[i] = entries[i + excess];
        for (auto i = capacity; i < count; ++i) entries[i] = nullptr;
        count = capacity;
        return excess;
    }
};
}
