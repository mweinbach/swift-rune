#if defined(_WIN32)
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cstring>
#include "RuneDesktopText.h"

namespace {
using Open = void *(__cdecl *)(int32_t, const char *, const uint16_t *, int32_t, int32_t *);
using SetText = void (__cdecl *)(void *, const uint16_t *, int32_t, int32_t *);
using Next = int32_t (__cdecl *)(void *);
using Close = void (__cdecl *)(void *);

struct Api {
    Open open{};
    SetText setText{};
    Next next{};
    Close close{};
};

template <typename T> T resolve(HMODULE module, const char *name) {
    FARPROC proc = GetProcAddress(module, name);
    static_assert(sizeof(T) == sizeof(proc), "Windows function pointer ABI");
    T value;
    std::memcpy(&value, &proc, sizeof(value));
    return value;
}

const Api &api() {
    // Initialized by the first warm-up. Retain the module for the lifetime
    // of all iterators, including thread-local destructors.
    static const Api loaded = [] {
        HMODULE dll = LoadLibraryExW(L"icu.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!dll) return Api{};
        return Api{resolve<Open>(dll, "ubrk_open"), resolve<SetText>(dll, "ubrk_setText"),
                   resolve<Next>(dll, "ubrk_next"), resolve<Close>(dll, "ubrk_close")};
    }();
    return loaded;
}

constexpr int32_t word = 1; // UBRK_WORD
constexpr uint16_t empty[] = {0};
constexpr const char *languages[] = {"th", "lo", "km", "my", "ja"};
constexpr int32_t count = sizeof(languages) / sizeof(languages[0]);

struct Iterator {
    void *value = nullptr;
    void reset() {
        if (value) api().close(value);
        value = nullptr;
    }
    ~Iterator() { reset(); }
};

// Detach on failures as well as success. A cached iterator must never point
// into a Swift array after the call returns.
struct Detach {
    Iterator &iterator;
    ~Detach() {
        if (!iterator.value) return;
        int32_t status = 0;
        api().setText(iterator.value, empty, 0, &status);
        if (status > 0) iterator.reset();
    }
};

int32_t collect(void *iterator, int32_t units, int32_t *ends) {
    int32_t n = 0, last = 0;
    for (;;) {
        const int32_t end = api().next(iterator);
        if (end == -1) return n;
        if (end <= last || end > units || n >= units) return -1;
        ends[n++] = last = end;
    }
}
}

int32_t rune_windows_dictionary_word_ends(int32_t language, const uint16_t *text,
                                          int32_t units, int32_t *ends, int32_t reuse) {
    if (language < 0 || language >= count || units < 0 || (units && (!text || !ends))) return -1;
    if (units == 0) return 0;
    const auto &icu = api();
    if (!icu.open || !icu.next || !icu.close) return -1;
    int32_t status = 0;
    if (!reuse || !icu.setText) {
        Iterator once;
        once.value = icu.open(word, languages[language], text, units, &status);
        return status > 0 || !once.value ? -1 : collect(once.value, units, ends);
    }
    thread_local Iterator cache[count];
    auto &slot = cache[language];
    if (!slot.value) {
        slot.value = icu.open(word, languages[language], empty, 0, &status);
        if (!slot.value || status > 0) {
            slot.reset();
            return -1;
        }
    }
    Detach detach{slot};
    status = 0;
    icu.setText(slot.value, text, units, &status);
    return status > 0 ? -1 : collect(slot.value, units, ends);
}
#endif
