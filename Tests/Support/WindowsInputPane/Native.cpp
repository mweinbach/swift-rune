// A real HWND with a deterministic COM provider. No physical touch keyboard
// or user input is needed. Build as one translation unit with ole32 & user32.
#if defined(_WIN32)
#include "../../../Sources/CRuneWin32/InputPane.cpp"
#include <cassert>
#include <cstdio>

namespace {
struct Provider final : public IFrameworkInputPane {
    LONG refs{1};
    IFrameworkInputPaneHandler *sink{};
    RECT location{};
    int locations{}, removed{};
    bool fail{}, detached{};
    RuneWinInputPane *closeOnLocation{};

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **output) override {
        if (!output) return E_POINTER;
        *output = nullptr;
        if (id != IID_IUnknown && id != paneIID) return E_NOINTERFACE;
        *output = this;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override { assert(refs > 0); return --refs; }
    HRESULT STDMETHODCALLTYPE Advise(IUnknown *, IFrameworkInputPaneHandler *, DWORD *) override {
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE AdviseWithHWND(HWND window, IFrameworkInputPaneHandler *handler, DWORD *cookie) override {
        assert(window && IsWindow(window) && !sink);
        void *unknown = nullptr;
        assert(handler->QueryInterface(handlerIID, &unknown) == S_OK && unknown);
        sink = (IFrameworkInputPaneHandler *)unknown;
        *cookie = 17;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Unadvise(DWORD cookie) override {
        assert(sink && cookie == 17);
        ++removed;
        detached = true;
        // Keep the listener alive after Unadvise, simulating a queued call.
        return sink->Hiding(FALSE);
    }
    HRESULT STDMETHODCALLTYPE Location(RECT *out) override {
        ++locations;
        if (closeOnLocation) rune_win_input_pane_close(closeOnLocation);
        assert(!detached);
        if (fail) return E_FAIL;
        *out = location;
        return S_OK;
    }
    RuneWinInputPane *attach(HWND hwnd) {
        assert(SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)));
        auto *binding = new RuneWinInputPane;
        binding->provider = this;
        AddRef();
        assert(binding->subscribe(hwnd) && locations == 1 && refs == 2);
        return binding;
    }
    void checkRemoval() {
        assert(removed == 1 && refs == 1 && sink);
        assert(SUCCEEDED(sink->Showing(&location, FALSE)));
        assert(SUCCEEDED(sink->Hiding(FALSE)));
        assert(!sink->Release());
        sink = nullptr;
    }
};
}

int main() {
    HWND hwnd = CreateWindowExW(0, L"STATIC", L"Rune pane", WS_POPUP, 60, 100, 235, 320,
                                nullptr, nullptr, nullptr, nullptr);
    assert(hwnd);
    // A failed registration in an existing MTA must never uninitialize it.
    assert(CoInitializeEx(nullptr, COINIT_MULTITHREADED) == S_OK);
    assert(!rune_win_input_pane_open(hwnd));
    assert(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED) == RPC_E_CHANGED_MODE);
    CoUninitialize();
    assert(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED) == S_OK);
    auto *system = rune_win_input_pane_open(hwnd);
    if (system) rune_win_input_pane_close(system);
    for (int iteration = 0; iteration != 256; ++iteration) {
        Provider fake;
        float dpi = 1;
        const Rect client = geometry(hwnd, dpi);
        assert(!client.empty());
        fake.location = {client.left-1, client.bottom-96, client.right+100, client.bottom+75};
        auto *binding = fake.attach(hwnd);
        assert(rune_win_input_pane_take_wake(binding) && !rune_win_input_pane_take_wake(binding));
        assert(rune_win_input_pane_inset(binding, 1) == 96.0f/dpi);
        assert(rune_win_input_pane_focus(binding, true, false, false, 1) < 0 && fake.locations == 1);
        assert(SUCCEEDED(fake.sink->Hiding(FALSE)));
        assert(!rune_win_input_pane_inset(binding, 1));
        rune_win_input_pane_hardware_key(binding);
        assert(rune_win_input_pane_focus(binding, true, true, true, 1) < 0 && fake.locations == 1);
        rune_win_input_pane_tablet_mode(binding);
        fake.fail = true;
        assert(rune_win_input_pane_focus(binding, true, true, true, 1) < 0 && fake.locations == 2);
        fake.fail = false;
        assert(rune_win_input_pane_focus(binding, true, true, true, 1) == 96.0f/dpi && fake.locations == 3);
        assert(SUCCEEDED(fake.sink->Showing(nullptr, FALSE)));
        assert(rune_win_input_pane_inset(binding, 1) == 0);
        assert(SUCCEEDED(fake.sink->Hiding(FALSE)));
        if (iteration % 2) {
            fake.closeOnLocation = binding;
            assert(rune_win_input_pane_focus(binding, true, true, true, 1) < 0);
        } else {
            rune_win_input_pane_close(binding);
        }
        fake.checkRemoval();
    }
    CoUninitialize();
    // A leaked S_FALSE reference would leave the thread in the STA.
    assert(CoInitializeEx(nullptr, COINIT_MULTITHREADED) == S_OK);
    CoUninitialize();
    assert(DestroyWindow(hwnd));
    puts("Passed 256 HWND input-pane subscriptions, DPI, late callbacks, nested close and STA/MTA checks.");
}
#endif
