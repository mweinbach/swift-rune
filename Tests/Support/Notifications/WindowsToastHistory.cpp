// Runs on any C++17 host, without a notification center or registry mutation.
#include "../../../Sources/CRuneNotify/WindowsToastHistory.hpp"
#include <cassert>
#include <string>
#include <vector>

struct Toast {
    std::wstring app, tag;
    int detaches = 0;
    std::wstring group = L"rune";

    bool matches_group(const wchar_t* appID, const wchar_t* toastGroup) const {
        return app == appID && group == toastGroup;
    }

    bool matches(const wchar_t* appID, const wchar_t* toastTag) const {
        return app == appID && tag == toastTag;
    }
};

using History = rune_notify::ToastHistory<Toast>;
static void detach(Toast* item) {
    if (item) assert(++item->detaches == 1);
}

int main() {
    using rune_notify::resolve_setting;
    assert(resolve_setting(0, 0) == 0);
    assert(resolve_setting(0, 4) == 4);
    assert(resolve_setting(static_cast<int>(0x80070490u), -1) == 0);
    assert(resolve_setting(static_cast<int>(0x80070005u), 0) == -1);
    History h;
    assert(h.limit() == 256);
    std::vector<Toast> toasts;
    toasts.reserve(259);
    for (int i = 0; i < 257; ++i) {
        toasts.push_back({L"one", std::to_wstring(i)});
        auto& current = toasts.back();
        auto* old = h.insert(L"one", current.tag.c_str(), &current);
        if (i < 256) assert(!old);
        else assert(old == &toasts[0]);
        detach(old);
    }
    assert(h.size() == 256);
    toasts.push_back({L"one", L"4"});
    auto* replaced = h.insert(L"one", L"4", &toasts.back());
    assert(replaced == &toasts[4] && h.size() == 256);
    detach(replaced);
    toasts.push_back({L"two", L"4"});
    auto* oldest = h.insert(L"two", L"4", &toasts.back());
    assert(oldest == &toasts[1]);
    detach(oldest);
    History::Evictions evictions;
    auto count = h.set_limit(2, evictions);
    assert(count == 254 && h.size() == 2);
    assert(evictions[0] == &toasts[2] && evictions[1] == &toasts[3] && evictions[2] == &toasts[5]);
    for (std::size_t i = 0; i < count; ++i) detach(evictions[i]);
    count = h.set_limit(0, evictions);
    assert(count == 1 && h.limit() == 1 && evictions[0] == &toasts[257]);
    detach(evictions[0]);
    assert(!h.remove(L"one", L"4"));
    detach(h.remove(L"two", L"4"));
    assert(!h.remove(L"two", L"4") && h.size() == 0);
    assert(h.set_limit(9999, evictions) == 0 && h.limit() == 4096);
    for (auto& item : toasts) assert(item.detaches == 1);
    Toast a{L"one", L"x", 0, L"g:chat"}, b{L"one", L"y", 0, L"g:chat"};
    Toast other{L"two", L"x", 0, L"g:chat"}, plain{L"one", L"z"};
    for (auto* toast : {&a, &plain, &other, &b}) {
        assert(!h.insert(toast->app.c_str(), toast->tag.c_str(), toast));
    }
    assert(h.find(L"one", L"x") == &a && h.find(L"two", L"x") == &other);
    assert(h.remove_group(L"one", L"g:chat", evictions) == 2);
    assert(evictions[0] == &a && evictions[1] == &b);
    detach(evictions[0]);
    detach(evictions[1]);
    assert(h.size() == 2 && h.find(L"one", L"x") == nullptr);
    assert(h.remove_group(L"one", L"g:chat", evictions) == 0);
    assert(h.remove(L"two", L"x") == &other);
    assert(h.remove(L"one", L"z") == &plain);
    assert(h.size() == 0);
}
