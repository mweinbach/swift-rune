// Windows SDK only. Exercise the production dispatcher and WinRT event
// lifetime without registering an app ID or showing anything to the user.
#ifdef _WIN32
#include "../../../Sources/CRuneNotify/WindowsToast.cpp"
#include <cassert>
#include <thread>

int main() {
    std::thread::id worker;
    PostedToast* retained = nullptr;
    std::thread fresh([&] {
        auto caller = std::this_thread::get_id();
        assert(apartment()->runSync([&] {
            worker = std::this_thread::get_id();
            assert(caller != worker);
            assert(CoInitializeEx(nullptr, COINIT_MULTITHREADED) == S_FALSE);
            CoUninitialize();
            auto entry = std::make_unique<PostedToast>();
            entry->tag = L"retained-tag";
            entry->group = L"rune";
            const wchar_t xml[] = LR"(<toast><visual><binding template="ToastGeneric"><text>Hello</text></binding></visual></toast>)";
            assert(SUCCEEDED(makeToast(xml, 0, 0, *entry)));
            assert(SUCCEEDED(entry->attach([](void*, const wchar_t*, const RuneNotifyInput*, size_t) {}, nullptr)));
            retained = entry.release();
        }));
        assert(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED) == S_OK);
        CoUninitialize();
    });
    fresh.join();

    std::thread sta([&] {
        assert(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED) == S_OK);
        assert(apartment()->runSync([&] {
            assert(worker == std::this_thread::get_id());
            ComPtr<IToastNotification2> options;
            assert(SUCCEEDED(retained->toast.As(&options)));
            HString tag, group;
            assert(SUCCEEDED(options->get_Tag(tag.GetAddressOf())));
            assert(SUCCEEDED(options->get_Group(group.GetAddressOf())));
            assert(retained->tag == tag.GetRawBuffer(nullptr));
            assert(retained->group == group.GetRawBuffer(nullptr));
            auto gate = retained->gate;
            delete retained;
            assert(!gate.isLive());
        }));
        assert(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED) == S_FALSE);
        CoUninitialize();
        CoUninitialize();
        assert(CoInitializeEx(nullptr, COINIT_MULTITHREADED) == S_OK);
        CoUninitialize();
    });
    sta.join();
}
#endif
